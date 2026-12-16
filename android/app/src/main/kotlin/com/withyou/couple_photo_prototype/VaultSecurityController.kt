package com.withyou.couple_photo_prototype

import android.app.NotificationManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.AudioAttributes
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.system.Os
import android.view.Surface
import android.view.WindowManager
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.exifinterface.media.ExifInterface
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.MessageDigest
import java.security.UnrecoverableKeyException
import java.util.Arrays
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * Android Keystore 硬件保护的 `vault_header.json` 防篡改 HMAC 签名器。
 * 若极端机型不支持 Keystore HmacSHA256，平滑回落到私有目录固定 32B 随机密钥文件，永不崩溃。
 */
private class AndroidVaultIntegritySigner(
    context: Context,
) : VaultIntegritySigner {
    companion object {
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val HMAC_KEY_ALIAS = "withyou_vault_header_hmac_v1"
        private const val PREFS_NAME = "withyou_vault_prefs"
        private const val PREF_HMAC_KEY_ID = "header_hmac_key_id"
        private const val PREF_HMAC_BACKEND = "header_hmac_backend"
        private const val BACKEND_KEYSTORE = "ks"
        private const val BACKEND_FALLBACK = "fb"
        private const val FALLBACK_KEY_FILE = ".vault_hmac_fallback"
    }

    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val lock = Any()

    override val keyId: String by lazy {
        synchronized(lock) {
            prefs.getString(PREF_HMAC_KEY_ID, null)?.takeIf { it.isNotBlank() }
                ?: UUID.randomUUID().toString().also {
                    VaultAndroidCompat.commitPrefs(prefs.edit().putString(PREF_HMAC_KEY_ID, it))
                }
        }
    }

    override fun computeMac(payload: ByteArray): ByteArray {
        synchronized(lock) {
            val boundBackend = prefs.getString(PREF_HMAC_BACKEND, null)
            if (boundBackend == BACKEND_FALLBACK) {
                return computeFallbackMac(payload)
            }
            if (boundBackend == BACKEND_KEYSTORE) {
                // 已绑定硬件 Keystore 后，遇瞬态异常绝不静默切换 Fallback 密钥导致 MAC 不匹配触发 5 分钟死锁
                val keystoreKey = getExistingKeystoreHmacKey()
                    ?: throw IOException("AndroidKeyStore HMAC key temporarily unavailable.")
                return try {
                    val mac = Mac.getInstance("HmacSHA256")
                    mac.init(keystoreKey)
                    mac.doFinal(payload)
                } catch (error: Exception) {
                    throw IOException("AndroidKeyStore HMAC computation failed.", error)
                }
            }
            // 首次初始化自动探测：优先绑定 AndroidKeyStore；仅当机型硬件明确不支持或已存在历史 Fallback 文件时绑定 Fallback
            val fallbackFile = File(appContext.filesDir, FALLBACK_KEY_FILE)
            val existingKsKey = getExistingKeystoreHmacKey()
            if (existingKsKey == null && fallbackFile.isFile && fallbackFile.length() == 32L) {
                VaultAndroidCompat.commitPrefs(prefs.edit().putString(PREF_HMAC_BACKEND, BACKEND_FALLBACK))
                return computeFallbackMac(payload)
            }
            val keystoreKey = existingKsKey ?: createKeystoreHmacKeyOrNull()
            if (keystoreKey != null) {
                try {
                    val mac = Mac.getInstance("HmacSHA256")
                    mac.init(keystoreKey)
                    val result = mac.doFinal(payload)
                    VaultAndroidCompat.commitPrefs(prefs.edit().putString(PREF_HMAC_BACKEND, BACKEND_KEYSTORE))
                    return result
                } catch (error: Exception) {
                    if (existingKsKey != null) {
                        throw IOException("AndroidKeyStore HMAC computation failed.", error)
                    }
                }
            }
            VaultAndroidCompat.commitPrefs(prefs.edit().putString(PREF_HMAC_BACKEND, BACKEND_FALLBACK))
            return computeFallbackMac(payload)
        }
    }

    private fun getExistingKeystoreHmacKey(): SecretKey? {
        return try {
            val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
            ks.getKey(HMAC_KEY_ALIAS, null) as? SecretKey
        } catch (_: Exception) {
            null
        }
    }

    private fun createKeystoreHmacKeyOrNull(): SecretKey? {
        return try {
            val keyGen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_HMAC_SHA256, KEYSTORE_PROVIDER)
            val spec = KeyGenParameterSpec.Builder(
                HMAC_KEY_ALIAS,
                KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY,
            )
                .setKeySize(256)
                .build()
            keyGen.init(spec)
            keyGen.generateKey()
        } catch (_: Exception) {
            null
        }
    }

    private fun computeFallbackMac(payload: ByteArray): ByteArray {
        val file = File(appContext.filesDir, FALLBACK_KEY_FILE)
        val keyBytes = if (file.isFile && file.length() == 32L) {
            file.readBytes()
        } else {
            val generated = VaultCryptoEngine.randomBytes(32)
            val tmp = File(appContext.filesDir, "$FALLBACK_KEY_FILE.tmp.${UUID.randomUUID()}")
            var persisted = false
            try {
                FileOutputStream(tmp).use { fos ->
                    fos.write(generated)
                    fos.flush()
                    fos.fd.sync()
                }
                Os.rename(tmp.absolutePath, file.absolutePath)
                persisted = true
            } catch (error: Exception) {
                Arrays.fill(generated, 0.toByte())
                throw IOException("Failed to persist fallback vault HMAC key.", error)
            } finally {
                if (!persisted) tmp.delete()
            }
            generated
        }
        val mac = Mac.getInstance("HmacSHA256")
        return try {
            mac.init(SecretKeySpec(keyBytes, "HmacSHA256"))
            mac.doFinal(payload)
        } finally {
            Arrays.fill(keyBytes, 0.toByte())
        }
    }
}

/**
 * 轻量反射兼容层：在真机 Android 上 100% 透传原生 API（`SharedPreferences.Editor.commit`、
 * `SystemClock.elapsedRealtime`、`Settings.Global.BOOT_COUNT`、`AudioManager` / `AudioFocusRequest`、
 * `MediaPlayer.setOnCompletionListener`、`WithYouWidgetRenderer.evictThumbForSourcePath`），
 * 同时保持单文件离线 JVM 测试脚手架零未定义符号依赖。
 */
private object VaultAndroidCompat {
    fun commitPrefs(editor: Any) {
        try {
            val m = editor.javaClass.getMethod("commit")
            m.invoke(editor)
            return
        } catch (_: Throwable) {
        }
        try {
            val applyMethod = editor.javaClass.getMethod("apply")
            applyMethod.invoke(editor)
        } catch (_: Throwable) {
        }
    }

    fun elapsedRealtimeMs(): Long {
        try {
            val clazz = Class.forName("android.os.SystemClock")
            val res = clazz.getMethod("elapsedRealtime").invoke(null)
            if (res is Long) return res
        } catch (_: Throwable) {
        }
        return System.nanoTime() / 1_000_000L
    }

    fun readBootCount(context: Context): Int {
        return try {
            val resolver = context.javaClass.getMethod("getContentResolver").invoke(context) ?: return -1
            val crClass = Class.forName("android.content.ContentResolver")
            val globalClass = Class.forName("android.provider.Settings\$Global")
            val getInt = globalClass.getMethod("getInt", crClass, String::class.java, Int::class.javaPrimitiveType)
            (getInt.invoke(null, resolver, "boot_count", -1) as? Int) ?: -1
        } catch (_: Throwable) {
            -1
        }
    }

    fun evictWidgetThumbForSourcePath(context: Context, sourcePath: String) {
        try {
            val rendererClass = Class.forName("com.withyou.couple_photo_prototype.WithYouWidgetRenderer")
            val instance = rendererClass.getField("INSTANCE").get(null)
            val method = rendererClass.getMethod("evictThumbForSourcePath", Context::class.java, String::class.java)
            method.invoke(instance, context, sourcePath)
        } catch (_: Throwable) {
        }
    }

    fun setOnCompletionListener(player: MediaPlayer, onComplete: () -> Unit) {
        try {
            val listenerClass = Class.forName("android.media.MediaPlayer\$OnCompletionListener")
            val proxy = Proxy.newProxyInstance(
                listenerClass.classLoader,
                arrayOf(listenerClass),
            ) { _, method, _ ->
                if (method.name == "onCompletion") {
                    onComplete()
                }
                null
            }
            MediaPlayer::class.java.getMethod("setOnCompletionListener", listenerClass).invoke(player, proxy)
        } catch (_: Throwable) {
        }
    }

    class AudioFocusBridge(
        private val context: Context,
        private val handler: Handler,
        private val onLoss: () -> Unit,
    ) {
        @Volatile
        private var hasFocus: Boolean = false
        private var audioManagerObj: Any? = null
        private var focusListenerProxy: Any? = null
        private var focusRequestObj: Any? = null

        private fun resolveAudioManager(): Any? {
            audioManagerObj?.let { return it }
            return try {
                val m = context.javaClass.getMethod("getSystemService", String::class.java)
                m.invoke(context, "audio")?.also { audioManagerObj = it }
            } catch (_: Throwable) {
                null
            }
        }

        private fun resolveListenerProxy(listenerInterface: Class<*>): Any {
            focusListenerProxy?.let { return it }
            val proxy = Proxy.newProxyInstance(
                listenerInterface.classLoader,
                arrayOf(listenerInterface),
            ) { _, method, args ->
                if (method.name == "onAudioFocusChange" && args != null && args.isNotEmpty()) {
                    val change = (args[0] as? Int) ?: 0
                    // AUDIOFOCUS_LOSS = -1, AUDIOFOCUS_LOSS_TRANSIENT = -2
                    if (change == -1 || change == -2) {
                        hasFocus = false
                        onLoss()
                    }
                }
                null
            }
            focusListenerProxy = proxy
            return proxy
        }

        fun requestFocus() {
            if (hasFocus) return
            val manager = resolveAudioManager() ?: return
            val granted = try {
                val amClass = Class.forName("android.media.AudioManager")
                val listenerInterface = Class.forName("android.media.AudioManager\$OnAudioFocusChangeListener")
                val listener = resolveListenerProxy(listenerInterface)
                if (Build.VERSION.SDK_INT >= 26) {
                    val reqClass = Class.forName("android.media.AudioFocusRequest")
                    val req = focusRequestObj ?: run {
                        val builderClass = Class.forName("android.media.AudioFocusRequest\$Builder")
                        // AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK = 3
                        val builder = builderClass.getConstructor(Int::class.javaPrimitiveType).newInstance(3)
                        val attrs = AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                            .build()
                        builderClass.getMethod("setAudioAttributes", AudioAttributes::class.java).invoke(builder, attrs)
                        builderClass.getMethod("setOnAudioFocusChangeListener", listenerInterface, Handler::class.java)
                            .invoke(builder, listener, handler)
                        builderClass.getMethod("build").invoke(builder).also { focusRequestObj = it }
                    }
                    val res = amClass.getMethod("requestAudioFocus", reqClass).invoke(manager, req) as? Int
                    res == 1 // AUDIOFOCUS_REQUEST_GRANTED
                } else {
                    val reqMethod = amClass.getMethod(
                        "requestAudioFocus",
                        listenerInterface,
                        Int::class.javaPrimitiveType,
                        Int::class.javaPrimitiveType,
                    )
                    // STREAM_MUSIC = 3, AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK = 3
                    (reqMethod.invoke(manager, listener, 3, 3) as? Int) == 1
                }
            } catch (_: Throwable) {
                false
            }
            hasFocus = granted
        }

        fun abandonFocus() {
            if (!hasFocus) return
            hasFocus = false
            val manager = resolveAudioManager() ?: return
            try {
                val amClass = Class.forName("android.media.AudioManager")
                if (Build.VERSION.SDK_INT >= 26) {
                    val reqClass = Class.forName("android.media.AudioFocusRequest")
                    val req = focusRequestObj ?: return
                    amClass.getMethod("abandonAudioFocusRequest", reqClass).invoke(manager, req)
                } else {
                    val listenerInterface = Class.forName("android.media.AudioManager\$OnAudioFocusChangeListener")
                    val listener = focusListenerProxy ?: return
                    amClass.getMethod("abandonAudioFocus", listenerInterface).invoke(manager, listener)
                }
            } catch (_: Throwable) {
            }
        }
    }
}

/**
 * V7.0 真隐私暗室 Android 原生安全控制器。
 *
 * - 通道：`couple_photo_prototype/vault`
 * - 双密码（主/伪装）PBKDF2-HMAC-SHA256 (120,000 次) + Android Keystore `KEK_bio` + `BiometricPrompt`
 * - 64KB 分块 `WYVM` AES-256-GCM 媒体加解密与全内存零落盘图片解码（`<750KB` JPEG / `<=12MB` 动图透传）
 * - `VaultMediaDataSource` + `MediaPlayer` 零明文落盘暗室音视频流式播放
 * - 动态 `FLAG_SECURE` 与切后台立即清零内存 DEK + 释放流式播放器
 */
class VaultSecurityController(
    private val activity: FragmentActivity,
    private val storageGate: StorageMaintenanceGate,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/vault"

        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val BIO_KEY_ALIAS = "withyou_vault_kek_bio_v1"
        private const val PREFS_NAME = "withyou_vault_prefs"
        private const val PREF_SCREEN_SECURE = "screen_secure_enabled"
        private const val PREF_HEADER_BOUND = "vault_header_bound"
        private const val PREF_MIGRATION_PENDING = "vault_migration_pending"
        private const val PREF_LOCKOUT_MONO_DEADLINE_MS = "vault_lockout_mono_deadline_ms"
        private const val PREF_LOCKOUT_BOOT_COUNT = "vault_lockout_boot_count"
        private const val PREF_GUEST_LOCKED = "guest_showcase_locked"
        private val guestLock = Any()
        @Volatile private var guestPersistenceFailure = false

        internal fun runIfGuestUnlocked(context: Context, action: () -> Unit) {
            synchronized(guestLock) {
                val locked = try {
                    guestPersistenceFailure || context.applicationContext
                        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        .getBoolean(PREF_GUEST_LOCKED, false)
                } catch (_: Exception) {
                    true
                }
                if (!locked) action()
            }
        }

        private const val HEADER_FILE_NAME = "vault_header.json"
        private const val VAULT_MEDIA_DIR = "vault_media"
        private const val DEFAULT_MAX_IMAGE_DIMENSION = 1280
        private const val MIN_IMAGE_DIMENSION = 64
        private const val MAX_IMAGE_DIMENSION = 2400

        /**
         * 同步落盘一次性异机迁移标志（供冷启崩溃恢复阶段在控制器实例化前调用）：
         * 避免进程被杀或冷启恢复替换暗室文件后因 `apply()` 异步丢失导致异机重签被拒。
         */
        @JvmStatic
        fun markCrossDeviceMigrationPending(context: Context) {
            val editor = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(PREF_HEADER_BOUND, false)
                .putBoolean(PREF_MIGRATION_PENDING, true)
                .putString(PREF_LOCKOUT_MONO_DEADLINE_MS, null)
                .putString(PREF_LOCKOUT_BOOT_COUNT, null)
            VaultAndroidCompat.commitPrefs(editor)
        }
    }

    private class VideoPlayerSession(
        val textureEntry: TextureRegistry.SurfaceTextureEntry,
        val surface: Surface,
        val mediaPlayer: MediaPlayer,
        val dataSource: VaultMediaDataSource,
        var muted: Boolean,
        var pendingPrepareResult: MethodChannel.Result?,
    ) {
        val textureId: Long = textureEntry.id()
        val prepareReplied = AtomicBoolean(false)
        var prepared: Boolean = false
        var disposed: Boolean = false
        var displayWidth: Int = 0
        var displayHeight: Int = 0
        var durationMs: Int = 0
    }

    private class AudioPlayerSession(
        val mediaPlayer: MediaPlayer,
        val dataSource: VaultMediaDataSource,
        var pendingPlayResult: MethodChannel.Result?,
    ) {
        val playReplied = AtomicBoolean(false)
        @Volatile
        var disposed: Boolean = false
    }

    private val appContext: Context = activity.applicationContext
    private val filesDir: File = appContext.filesDir
    private val headerFile: File = File(filesDir, HEADER_FILE_NAME)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val integritySigner: VaultIntegritySigner = AndroidVaultIntegritySigner(appContext)
    private val mainHandler = Handler(Looper.getMainLooper())

    private val threadSeq = AtomicInteger(1)
    private val vaultExecutor = Executors.newFixedThreadPool(
        2,
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-vault-${threadSeq.getAndIncrement()}").apply {
                isDaemon = true
            }
        },
    )
    private val tempPurgeExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "withyou-vault-purge").apply {
            isDaemon = true
        }
    }

    private val sessionLock = Any()
    private val headerLock = Any()
    private val journalLock = Any()
    private val sessionEpoch = AtomicLong(0L)
    private val backgroundEpoch = AtomicLong(0L)
    @Volatile
    private var hostForeground: Boolean = true
    @Volatile
    private var disposed: Boolean = false
    private var activeMode: VaultMode = VaultMode.NONE
    private var activeDek: ByteArray? = null

    private var methodChannel: MethodChannel? = null
    private var textureRegistry: TextureRegistry? = null
    private var activeVideoSession: VideoPlayerSession? = null
    private var activeAudioSession: AudioPlayerSession? = null
    private var activeBiometricPrompt: BiometricPrompt? = null
    private var activeBiometricCancelCallback: (() -> Unit)? = null
    private val vaultAudioFocusBridge = VaultAndroidCompat.AudioFocusBridge(
        context = appContext,
        handler = mainHandler,
        onLoss = {
            runOnMainThread {
                pauseActiveVaultPlaybackForFocusOrPause()
            }
        },
    )
    @Volatile
    private var onVaultLockedListener: (() -> Unit)? = null
    @Volatile
    private var lastAppliedScreenSecureFlag: Boolean? = null
    private val transientSecureLock = Any()
    private val transientSecureTokens = ConcurrentHashMap<String, Int>()
    @Volatile
    private var cachedStatusSnapshot: Map<String, Any>? = null
    private val pendingScreenSecureSyncRunnable = Runnable {
        if (!disposed) {
            applyScreenSecureFlagOnMainThread(shouldApplyScreenSecureFlag())
        }
    }

    fun register(messenger: BinaryMessenger, textureRegistry: TextureRegistry) {
        this.textureRegistry = textureRegistry
        val channel = MethodChannel(messenger, METHOD_CHANNEL)
        channel.setMethodCallHandler(::onMethodCall)
        this.methodChannel = channel

        // 恢复持久化的全局防截屏窗口标志（或当前暗室解锁态保护）。
        if (shouldApplyScreenSecureFlag()) {
            applyScreenSecureFlagOnMainThread(true)
        }
    }

    /** 绑定暗室锁定回调（供 `MainActivity` 通知 `VoiceNoteController` 立即停播并清空临时明文语音）。 */
    fun setOnVaultLockedListener(listener: (() -> Unit)?) {
        onVaultLockedListener = listener
    }

    /**
     * App 回到前台时由 `MainActivity.onResume()` 调用：
     * 标记前台态并按当前「全局防截屏偏好 || 暗室解锁态」同步窗口 `FLAG_SECURE`。
     */
    fun onAppResumed() {
        if (disposed) return
        hostForeground = true
        syncScreenSecureFlagOnMainThread()
    }

    /**
     * App 半遮挡或失焦暂停时由 `MainActivity.onPause()` 调用：
     * 立即暂停暗室音视频并归还系统音频焦点（不锁定暗室，避免弹出系统对话框时中断业务）。
     */
    fun onAppPaused() {
        if (disposed) return
        runOnMainThread {
            pauseActiveVaultPlaybackForFocusOrPause()
        }
    }

    /**
     * 备份恢复覆盖本机暗室分舱后由 `MainActivity` / `BackupArchiveController` 通知：
     * 同步 `commit()` 落盘一次性异机迁移标记并立即清空旧内存密钥锁定（P1-2）。
     */
    fun onVaultReplacedByBackupRestore() {
        markCrossDeviceMigrationPending(appContext)
        clearInMemoryKeyAndLock()
        cachedStatusSnapshot = null
        onAppBackgrounded()
    }

    /**
     * App 切后台时由 `MainActivity.onStop()` 同步调用：
     * 立刻标记离屏代际、清零内存 DEK、切 `mode="none"`、取消在途生物识别弹窗、停播并异步抹除临时明文语音。
     */
    fun onAppBackgrounded() {
        hostForeground = false
        backgroundEpoch.incrementAndGet()
        clearInMemoryKeyAndLock()
        try { onVaultLockedListener?.invoke() } catch (_: Exception) {}
        scheduleAsyncPurgeVaultVoiceTemp()
        runOnMainThread {
            cancelActiveBiometricPrompt()
            releaseVideoSessionLocked("Vault locked due to app backgrounding")
            releaseAudioSessionLocked()
            abandonVaultAudioFocus()
        }
    }

    /** Activity 销毁时彻底清零密钥、释放所有流式播放器并关闭线程池。 */
    fun dispose() {
        disposed = true
        hostForeground = false
        backgroundEpoch.incrementAndGet()
        synchronized(transientSecureLock) {
            transientSecureTokens.clear()
        }
        mainHandler.removeCallbacks(pendingScreenSecureSyncRunnable)
        clearInMemoryKeyAndLock()
        try { onVaultLockedListener?.invoke() } catch (_: Exception) {}
        purgeVaultVoiceTemp(appContext.cacheDir)
        onVaultLockedListener = null
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        textureRegistry = null
        runOnMainThread {
            cancelActiveBiometricPrompt()
            releaseVideoSessionLocked("Vault controller disposed")
            releaseAudioSessionLocked()
            abandonVaultAudioFocus()
        }
        vaultExecutor.shutdownNow()
        tempPurgeExecutor.shutdownNow()
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.error(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault controller disposed.", null)
            return
        }
        when (call.method) {
            "guestStatus" -> submitVaultTask(result, "guest_status") {
                val decoyActive = synchronized(sessionLock) { activeMode == VaultMode.DECOY }
                mapOf(
                    "locked" to guestIsLocked(),
                    "biometric" to isBiometricAvailable(),
                    "primary" to synchronized(headerLock) {
                        !decoyActive &&
                            (try { readHeaderOrNull() != null } catch (_: Exception) { false })
                    },
                )
            }
            "guestBegin" -> submitVaultTask(result, "guest_begin") {
                synchronized(guestLock) {
                    val decoyActive = synchronized(sessionLock) { activeMode == VaultMode.DECOY }
                    val hasPrimary = synchronized(headerLock) {
                        try { readHeaderOrNull() != null } catch (_: Exception) { false }
                    }
                    if (decoyActive || (!hasPrimary && !isBiometricAvailable())) false
                    else if (guestIsLocked()) true
                    else {
                        val committed = prefs.edit().putBoolean(PREF_GUEST_LOCKED, true).commit()
                        if (!committed) {
                            // A failed commit may still update the in-memory preferences.
                            guestPersistenceFailure = !prefs.edit()
                                .putBoolean(PREF_GUEST_LOCKED, false).commit()
                        }
                        if (committed) {
                            clearInMemoryKeyAndLock()
                            try { onVaultLockedListener?.invoke() } catch (_: Exception) {}
                            scheduleAsyncPurgeVaultVoiceTemp()
                            try {
                                (appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)?.cancelAll()
                            } catch (_: Exception) {}
                        }
                        committed
                    }
                }
            }
            "guestExit" -> {
                val pin = call.argument<String>("pin")
                if (pin != null) {
                    submitVaultTask(result, "guest_exit_pin") { guestExitWithPin(pin) }
                } else {
                    guestExitWithBiometric(result)
                }
            }
            "getVaultStatus" -> submitVaultTask(result, "status") {
                buildStatusMap()
            }
            "setupVault" -> {
                val primaryPin = call.argument<String>("primaryPin")
                val decoyPin = call.argument<String>("decoyPin")
                val enableBiometric = call.argument<Boolean>("enableBiometric") ?: false
                handleSetupVault(primaryPin, decoyPin, enableBiometric, result)
            }
            "unlockWithPin" -> {
                val pin = call.argument<String>("pin")
                submitVaultTask(result, "unlock_pin") {
                    handleUnlockWithPin(pin)
                }
            }
            "unlockWithBiometric" -> {
                val title = call.argument<String>("title")
                val subtitle = call.argument<String>("subtitle")
                handleUnlockWithBiometric(title, subtitle, result)
            }
            "lockVault" -> {
                clearInMemoryKeyAndLock()
                try { onVaultLockedListener?.invoke() } catch (_: Exception) {}
                scheduleAsyncPurgeVaultVoiceTemp()
                runOnMainThread {
                    cancelActiveBiometricPrompt()
                    releaseVideoSessionLocked("Vault locked")
                    releaseAudioSessionLocked()
                    abandonVaultAudioFocus()
                    syncScreenSecureFlagOnMainThread()
                    submitVaultTask(result, "lock") {
                        ErrorClassifier.DiagnosticRing.record("vault", "lock", "ok")
                        buildStatusMap()
                    }
                }
            }
            "changePins" -> {
                val currentPrimaryPin = call.argument<String>("currentPrimaryPin")
                val newPrimaryPin = call.argument<String>("newPrimaryPin")
                val newDecoyPin = call.argument<String>("newDecoyPin")
                val decoyAction = call.argument<String>("decoyAction")
                submitVaultTask(result, "change_pins") {
                    handleChangePins(currentPrimaryPin, newPrimaryPin, newDecoyPin, decoyAction)
                }
            }
            "setBiometricEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                handleSetBiometricEnabled(enabled, result)
            }
            "setScreenSecure" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                prefs.edit().putBoolean(PREF_SCREEN_SECURE, enabled).apply()
                if (enabled) {
                    // R1-S-19: 开启全局防截屏立即同步施加 FLAG_SECURE，消除 190ms 截屏/录屏竞态窗口
                    syncScreenSecureFlagOnMainThread()
                } else {
                    // 仅关闭放宽保护时保留 190ms 延迟，避免打断 Flutter 滑块退出动画
                    scheduleScreenSecureSyncAfterAnimation()
                }
                ErrorClassifier.DiagnosticRing.record("vault", "screen_secure", "ok")
                result.success(buildLightweightScreenSecureStatusMap(enabled))
            }
            "acquireTransientScreenSecure" -> {
                val token = call.argument<String>("token")?.trim().orEmpty().ifEmpty { "default" }
                val applied = acquireTransientScreenSecure(token)
                result.success(
                    mapOf(
                        "ok" to true,
                        "token" to token,
                        "activeCount" to activeTransientScreenSecureCount(),
                        "screenSecureApplied" to applied,
                    ),
                )
            }
            "releaseTransientScreenSecure" -> {
                val token = call.argument<String>("token")?.trim().orEmpty().ifEmpty { "default" }
                val applied = releaseTransientScreenSecure(token)
                result.success(
                    mapOf(
                        "ok" to true,
                        "token" to token,
                        "activeCount" to activeTransientScreenSecureCount(),
                        "screenSecureApplied" to applied,
                    ),
                )
            }
            "readVaultState" -> submitVaultTask(result, "read_state") {
                handleReadVaultState()
            }
            "writeVaultState" -> {
                val json = call.argument<String>("json")
                submitVaultTask(result, "write_state") {
                    handleWriteVaultState(json)
                }
            }
            "encryptFileIntoVault" -> {
                val sourcePath = call.argument<String>("sourcePath")
                val deleteSource = call.argument<Boolean>("deleteSource") ?: false
                submitVaultTask(result, "encrypt") {
                    handleEncryptFileIntoVault(sourcePath, deleteSource)
                }
            }
            "decryptFileFromVault" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                val targetDir = call.argument<String>("targetDir")
                val targetExtension = call.argument<String>("targetExtension")
                val deleteVaultFile = call.argument<Boolean>("deleteVaultFile") ?: false
                submitVaultTask(result, "decrypt") {
                    handleDecryptFileFromVault(vaultFileName, targetDir, targetExtension, deleteVaultFile)
                }
            }
            "readVaultImageBytes" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                val maxDimension = call.argument<Number>("maxDimension")?.toInt()
                val allowAnimated = call.argument<Boolean>("allowAnimated") ?: false
                submitVaultTask(result, "read_image") {
                    handleReadVaultImageBytes(vaultFileName, maxDimension, allowAnimated)
                }
            }
            "deleteVaultMedia" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                submitVaultTask(result, "delete_media") {
                    handleDeleteVaultMedia(vaultFileName)
                }
            }
            "openVaultVideo" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                val muted = call.argument<Boolean>("muted") ?: true
                val looping = call.argument<Boolean>("looping") ?: false
                handleOpenVaultVideo(vaultFileName, muted, looping, result)
            }
            "playVaultVideo" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                runOnMainThread { result.success(handlePlayVaultVideo(textureId)) }
            }
            "pauseVaultVideo" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                runOnMainThread { result.success(handlePauseVaultVideo(textureId)) }
            }
            "setVaultVideoMuted" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                val muted = call.argument<Boolean>("muted") ?: true
                runOnMainThread { result.success(handleSetVaultVideoMuted(textureId, muted)) }
            }
            "disposeVaultVideo" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                runOnMainThread { result.success(handleDisposeVaultVideo(textureId)) }
            }
            "playVaultAudio" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                val looping = call.argument<Boolean>("looping") ?: true
                handlePlayVaultAudio(vaultFileName, looping, result)
            }
            "stopVaultAudio" -> {
                runOnMainThread {
                    releaseAudioSessionLocked()
                    result.success(true)
                }
            }
            "beginTransferJournal" -> {
                val opId = call.argument<String>("opId")
                val direction = call.argument<String>("direction")
                val mode = call.argument<String>("mode")
                val phase = call.argument<String>("phase")
                val rawItemIds = call.argument<Any>("itemIds")
                submitVaultTask(result, "journal_begin") {
                    handleBeginTransferJournal(
                        opId = opId,
                        direction = direction,
                        requestedMode = mode,
                        rawItemIds = rawItemIds,
                        phase = phase,
                    )
                }
            }
            "updateTransferJournal" -> {
                val opId = call.argument<String>("opId")
                val phase = call.argument<String>("phase")
                val rawStagingPaths = call.argument<Any>("stagingPaths")
                val rawCleanupPaths = call.argument<Any>("cleanupPaths")
                submitVaultTask(result, "journal_update") {
                    handleUpdateTransferJournal(
                        opId = opId,
                        phase = phase,
                        rawStagingPaths = rawStagingPaths,
                        rawCleanupPaths = rawCleanupPaths,
                    )
                }
            }
            "readTransferJournals" -> submitVaultTask(result, "journal_read") {
                handleReadTransferJournals()
            }
            "completeTransferJournal" -> {
                val opId = call.argument<String>("opId")
                submitVaultTask(result, "journal_complete") {
                    handleCompleteTransferJournal(opId)
                }
            }
            "stageEncryptFileIntoVault" -> {
                val opId = call.argument<String>("opId")
                val photoId = call.argument<String>("photoId")
                val role = call.argument<String>("role")
                val sourcePath = call.argument<String>("sourcePath")
                submitVaultTask(result, "stage_encrypt") {
                    handleStageEncryptFileIntoVault(
                        opId = opId,
                        photoId = photoId,
                        role = role,
                        sourcePath = sourcePath,
                    )
                }
            }
            "publishStagedVaultFiles" -> {
                val opId = call.argument<String>("opId")
                val rawVaultFileNames = call.argument<Any>("vaultFileNames")
                submitVaultTask(result, "publish_staged") {
                    handlePublishStagedVaultFiles(opId, rawVaultFileNames)
                }
            }
            "cleanupStagedTransferFiles" -> {
                val opId = call.argument<String>("opId")
                submitVaultTask(result, "cleanup_staged") {
                    handleCleanupStagedTransferFiles(opId)
                }
            }
            "stageDecryptFileFromVault" -> {
                val opId = call.argument<String>("opId")
                val photoId = call.argument<String>("photoId")
                val role = call.argument<String>("role")
                val vaultFileName = call.argument<String>("vaultFileName")
                val targetDir = call.argument<String>("targetDir")
                val targetExtension = call.argument<String>("targetExtension")
                submitVaultTask(result, "stage_decrypt") {
                    handleStageDecryptFileFromVault(
                        opId = opId,
                        photoId = photoId,
                        role = role,
                        vaultFileName = vaultFileName,
                        targetDir = targetDir,
                        targetExtension = targetExtension,
                    )
                }
            }
            "commitStagedRestoredFiles" -> {
                val opId = call.argument<String>("opId")
                val rawFiles = call.argument<Any>("files")
                submitVaultTask(result, "commit_restored") {
                    handleCommitStagedRestoredFiles(opId, rawFiles)
                }
            }
            "encryptVoiceToVault" -> {
                val voiceFileName = call.argument<String>("voiceFileName").orEmpty()
                val vaultId = call.argument<String>("vaultId").orEmpty()
                val deleteSource = call.argument<Boolean>("deleteSource") ?: true
                submitVaultTask(result, "encrypt_voice") {
                    encryptVoiceToVault(voiceFileName, vaultId, deleteSource)
                }
            }
            "decryptVoiceFromVaultToPublic" -> {
                val vaultId = call.argument<String>("vaultId").orEmpty()
                val voiceFileName = call.argument<String>("voiceFileName").orEmpty()
                val deleteVaultFile = call.argument<Boolean>("deleteVaultFile") ?: true
                submitVaultTask(result, "decrypt_voice") {
                    decryptVoiceFromVaultToPublic(vaultId, voiceFileName, deleteVaultFile)
                }
            }
            "deleteVaultVoice" -> {
                val vaultId = call.argument<String>("vaultId").orEmpty()
                submitVaultTask(result, "delete_voice") {
                    deleteVaultVoice(vaultId)
                }
            }
            "purgeVaultVoiceTemp" -> {
                submitVaultTask(result, "purge_voice_tmp") {
                    purgeVaultVoiceTemp(appContext.cacheDir)
                }
            }
            else -> result.notImplemented()
        }
    }

    // =========================================================================
    // 状态查询、初始化、PIN 解锁与改密
    // =========================================================================

    private fun buildStatusMap(): Map<String, Any> {
        val header = synchronized(headerLock) { readHeaderOrNull() }
        val nowMs = System.currentTimeMillis()
        val mode: VaultMode
        val unlocked: Boolean
        synchronized(sessionLock) {
            mode = activeMode
            unlocked = activeMode != VaultMode.NONE && activeDek != null
        }
        val remainingMs = if (header != null) computeEffectiveRemainingLockoutMs(header, nowMs) else 0L
        val failedAttempts = header?.failedAttempts ?: 0
        val bioAvailable = isBiometricAvailable()
        // P1-1: 伪装模式下绝不暴露主暗室是否启用了生物识别。
        val bioEnabled = if (mode == VaultMode.DECOY) false else (header?.biometric != null && bioAvailable)
        val map = mapOf(
            "initialized" to (header != null),
            "unlocked" to unlocked,
            "mode" to mode.wireValue,
            "biometricAvailable" to bioAvailable,
            "biometricEnabled" to bioEnabled,
            "screenSecureEnabled" to isScreenSecureEnabled(),
            "lockoutRemainingMs" to remainingMs,
            "failedAttempts" to failedAttempts,
        )
        cachedStatusSnapshot = map
        return map
    }

    private fun buildLightweightScreenSecureStatusMap(enabled: Boolean): Map<String, Any> {
        val mode: VaultMode
        val unlocked: Boolean
        synchronized(sessionLock) {
            mode = activeMode
            unlocked = activeMode != VaultMode.NONE && activeDek != null
        }
        val base = cachedStatusSnapshot
        val updated = mapOf<String, Any>(
            "initialized" to ((base?.get("initialized") as? Boolean) ?: headerFile.isFile),
            "unlocked" to unlocked,
            "mode" to mode.wireValue,
            "biometricAvailable" to ((base?.get("biometricAvailable") as? Boolean) ?: false),
            "biometricEnabled" to if (mode == VaultMode.DECOY) {
                false
            } else {
                (base?.get("biometricEnabled") as? Boolean) ?: false
            },
            "screenSecureEnabled" to enabled,
            "lockoutRemainingMs" to ((base?.get("lockoutRemainingMs") as? Long) ?: 0L),
            "failedAttempts" to ((base?.get("failedAttempts") as? Int) ?: 0),
        )
        // 冷启尚未完成过真实 getVaultStatus 时，严禁把未查询硬件能力的占位值写回缓存快照
        if (base != null) {
            cachedStatusSnapshot = updated
        }
        return updated
    }

    private fun handleSetupVault(
        primaryPin: String?,
        decoyPin: String?,
        enableBiometric: Boolean,
        result: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        val startBgEpoch = backgroundEpoch.get()
        executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, result, "setup", err) }) {
            try {
                val pPin = primaryPin ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_PIN, "Primary PIN is required.")
                val normalizedDecoy = decoyPin?.takeIf { it.isNotEmpty() }
                val primaryDek = synchronized(headerLock) {
                    // P1-3: 严禁重复初始化覆盖既有 vault_header.json 导致原暗室 DEK 永久变砖。
                    if (headerFile.isFile) {
                        throw VaultException(
                            VaultCryptoEngine.ERR_VAULT_ALREADY_INITIALIZED,
                            "Vault is already initialized.",
                        )
                    }
                    ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
                    val nowMs = System.currentTimeMillis()
                    val (newHeader, dek) = VaultCryptoEngine.createInitialHeader(
                        primaryPin = pPin,
                        decoyPin = normalizedDecoy,
                        signer = integritySigner,
                        nowMs = nowMs,
                    )
                    deleteKeystoreBioKey()
                    storageGate.withSharedAccess {
                        if (headerFile.isFile) {
                            Arrays.fill(dek, 0.toByte())
                            throw VaultException(
                                VaultCryptoEngine.ERR_VAULT_ALREADY_INITIALIZED,
                                "Vault is already initialized.",
                            )
                        }
                        writeHeaderAtomic(newHeader)
                    }
                    syncMonotonicLockoutAnchor(newHeader, nowMs)
                    markHeaderBoundOnThisDevice()
                    dek
                }
                setActiveSessionIfForeground(VaultMode.PRIMARY, primaryDek, startBgEpoch)
                ErrorClassifier.DiagnosticRing.record("vault", "setup", "ok")

                if (enableBiometric && isBiometricAvailable()) {
                    val dekForBio = copyActiveDekForMode(VaultMode.PRIMARY)?.first
                    if (dekForBio != null) {
                        bindBiometricKeyWithPrompt(
                            primaryDekCopy = dekForBio,
                            title = "开启生物识别解锁",
                            subtitle = "验证指纹或面容以绑定隐私暗室",
                            onSuccess = {
                                executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, result, "setup", err) }) {
                                    replySuccessOnce(replied, result, buildStatusMap())
                                }
                            },
                            onCancelledOrError = { _, _ ->
                                // 首次初始化时用户取消生物识别绑定，保留已完成的 PIN 暗室。
                                executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, result, "setup", err) }) {
                                    replySuccessOnce(replied, result, buildStatusMap())
                                }
                            },
                        )
                        return@executeOnVaultPool
                    }
                }
                replySuccessOnce(replied, result, buildStatusMap())
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "setup", error)
            }
        }
    }

    private fun guestIsLocked(): Boolean =
        guestPersistenceFailure || prefs.getBoolean(PREF_GUEST_LOCKED, false)

    private fun clearGuestLock(startBgEpoch: Long): Boolean = synchronized(guestLock) {
        if (!guestIsLocked() || disposed || !hostForeground ||
            backgroundEpoch.get() != startBgEpoch) return@synchronized false
        if (!prefs.edit().putBoolean(PREF_GUEST_LOCKED, false).commit()) {
            guestPersistenceFailure = true
            // SharedPreferences can update memory despite a failed disk write.
            prefs.edit().putBoolean(PREF_GUEST_LOCKED, true).commit()
            return@synchronized false
        }
        guestPersistenceFailure = false
        true
    }

    private fun guestExitWithPin(pin: String): Boolean {
        if (!guestIsLocked()) return false
        val startBgEpoch = backgroundEpoch.get()
        val unlocked = synchronized(headerLock) {
            val header = readHeaderOrNull()
                ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
            val nowMs = System.currentTimeMillis()
            enforceMonotonicCooldownOrThrow(header, nowMs)
            VaultCryptoEngine.verifyPinAndUnlock(
                header = header,
                pin = pin,
                signer = integritySigner,
                nowMs = nowMs,
                allowCrossDeviceMigration = isCrossDeviceMigrationAllowed(),
                allowDecoy = false,
                onHeaderUpdated = { updated ->
                    storageGate.withSharedAccess { writeHeaderAtomic(updated) }
                    syncMonotonicLockoutAnchor(updated, nowMs)
                    markHeaderBoundOnThisDevice()
                },
            )
        }
        Arrays.fill(unlocked.dek, 0.toByte())
        return clearGuestLock(startBgEpoch)
    }

    private fun guestExitWithBiometric(channelResult: MethodChannel.Result) {
        val replied = AtomicBoolean(false)
        val startBgEpoch = backgroundEpoch.get()
        executeOnVaultPool(onRejected = { replyErrorOnce(replied, channelResult, "guest_exit_bio", it) }) {
            try {
                if (!guestIsLocked() || !isBiometricAvailable()) {
                    replySuccessOnce(replied, channelResult, false)
                    return@executeOnVaultPool
                }
                synchronized(headerLock) {
                    val header = readHeaderOrNull()
                    if (header != null) {
                        val nowMs = System.currentTimeMillis()
                        enforceMonotonicCooldownOrThrow(header, nowMs)
                        VaultCryptoEngine.checkBiometricUnlockPreconditions(
                            header = header,
                            signer = integritySigner,
                            nowMs = nowMs,
                            allowCrossDeviceMigration = isCrossDeviceMigrationAllowed(),
                            onHeaderUpdated = { penalized ->
                                storageGate.withSharedAccess { writeHeaderAtomic(penalized) }
                                syncMonotonicLockoutAnchor(penalized, nowMs)
                                markHeaderBoundOnThisDevice()
                            },
                        )
                    }
                }
                runOnMainThread {
                    if (disposed || !hostForeground || backgroundEpoch.get() != startBgEpoch ||
                        activity.isFinishing || activity.isDestroyed) {
                        replySuccessOnce(replied, channelResult, false)
                        return@runOnMainThread
                    }
                    try {
                        cancelActiveBiometricPrompt()
                        val prompt = BiometricPrompt(
                            activity,
                            ContextCompat.getMainExecutor(activity),
                            object : BiometricPrompt.AuthenticationCallback() {
                                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                                    activeBiometricPrompt = null
                                    activeBiometricCancelCallback = null
                                    executeOnVaultPool(onRejected = {
                                        replyErrorOnce(replied, channelResult, "guest_exit_bio", it)
                                    }) {
                                        try {
                                            // Recheck cooldown after an in-flight prompt.
                                            synchronized(headerLock) {
                                                readHeaderOrNull()?.let {
                                                    enforceMonotonicCooldownOrThrow(it, System.currentTimeMillis())
                                                }
                                            }
                                            replySuccessOnce(replied, channelResult, clearGuestLock(startBgEpoch))
                                        } catch (error: Throwable) {
                                            replyErrorOnce(replied, channelResult, "guest_exit_bio", error)
                                        }
                                    }
                                }
                                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                                    activeBiometricPrompt = null
                                    activeBiometricCancelCallback = null
                                    replySuccessOnce(replied, channelResult, false)
                                }
                            },
                        )
                        activeBiometricPrompt = prompt
                        activeBiometricCancelCallback = { replySuccessOnce(replied, channelResult, false) }
                        prompt.authenticate(BiometricPrompt.PromptInfo.Builder()
                            .setTitle("退出展示锁定")
                            .setSubtitle("验证机主身份")
                            .setNegativeButtonText("取消")
                            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                            .build())
                    } catch (error: Throwable) {
                        activeBiometricPrompt = null
                        activeBiometricCancelCallback = null
                        replyErrorOnce(replied, channelResult, "guest_exit_bio", error)
                    }
                }
            } catch (error: Throwable) {
                replyErrorOnce(replied, channelResult, "guest_exit_bio", error)
            }
        }
    }

    private fun handleUnlockWithPin(pin: String?): Map<String, Any> {
        val rawPin = pin ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_PIN, "PIN is required.")
        val startBgEpoch = backgroundEpoch.get()
        val unlocked = synchronized(headerLock) {
            val header = readHeaderOrNull()
                ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
            val nowMs = System.currentTimeMillis()
            enforceMonotonicCooldownOrThrow(header, nowMs)
            val allowMigration = isCrossDeviceMigrationAllowed()
            VaultCryptoEngine.verifyPinAndUnlock(
                header = header,
                pin = rawPin,
                signer = integritySigner,
                nowMs = nowMs,
                allowCrossDeviceMigration = allowMigration,
                onHeaderUpdated = { updated ->
                    storageGate.withSharedAccess {
                        writeHeaderAtomic(updated)
                    }
                    syncMonotonicLockoutAnchor(updated, nowMs)
                    markHeaderBoundOnThisDevice()
                },
            )
        }
        setActiveSessionIfForeground(unlocked.mode, unlocked.dek, startBgEpoch)
        ErrorClassifier.DiagnosticRing.record("vault", "unlock_pin", "ok")
        return buildStatusMap()
    }

    private fun handleChangePins(
        currentPrimaryPin: String?,
        newPrimaryPin: String?,
        newDecoyPin: String?,
        decoyAction: String? = null,
    ): Map<String, Any> {
        val current = currentPrimaryPin
            ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_PIN, "Current PIN is required.")
        val nextPrimary = newPrimaryPin
            ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_PIN, "New PIN is required.")
        val normalizedDecoy = newDecoyPin?.takeIf { it.isNotEmpty() }
        val startBgEpoch = backgroundEpoch.get()

        val currentMode = synchronized(sessionLock) { activeMode }

        // P1-1: 伪装模式下修改当前密码，仅验证并重封伪装 DEK，不动主密码/主 DEK 且绝不暴露双轨。
        if (currentMode == VaultMode.DECOY) {
            val decoyDek = synchronized(headerLock) {
                val header = readHeaderOrNull()
                    ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
                val nowMs = System.currentTimeMillis()
                enforceMonotonicCooldownOrThrow(header, nowMs)
                val allowMigration = isCrossDeviceMigrationAllowed()
                val (_, dek) = VaultCryptoEngine.changeDecoyPinInDecoyMode(
                    header = header,
                    currentDecoyPin = current,
                    newDecoyPin = nextPrimary,
                    signer = integritySigner,
                    nowMs = nowMs,
                    allowCrossDeviceMigration = allowMigration,
                    onHeaderUpdated = { updated ->
                        storageGate.withSharedAccess {
                            writeHeaderAtomic(updated)
                        }
                        syncMonotonicLockoutAnchor(updated, nowMs)
                        markHeaderBoundOnThisDevice()
                    },
                )
                dek
            }
            val keepDecoyUnlocked = synchronized(sessionLock) { activeMode == VaultMode.DECOY }
            if (keepDecoyUnlocked && hostForeground && backgroundEpoch.get() == startBgEpoch) {
                setActiveSessionIfForeground(VaultMode.DECOY, decoyDek, startBgEpoch)
            } else {
                Arrays.fill(decoyDek, 0.toByte())
            }
            ErrorClassifier.DiagnosticRing.record("vault", "change_pins", "ok")
            return buildStatusMap()
        }

        val primaryDek = synchronized(headerLock) {
            val header = readHeaderOrNull()
                ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
            ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
            val nowMs = System.currentTimeMillis()
            enforceMonotonicCooldownOrThrow(header, nowMs)
            val allowMigration = isCrossDeviceMigrationAllowed()
            val (_, dek) = VaultCryptoEngine.changePins(
                header = header,
                currentPrimaryPin = current,
                newPrimaryPin = nextPrimary,
                newDecoyPin = normalizedDecoy,
                existingDecoyDek = null,
                signer = integritySigner,
                nowMs = nowMs,
                allowCrossDeviceMigration = allowMigration,
                decoyAction = decoyAction,
                onHeaderUpdated = { updated ->
                    storageGate.withSharedAccess {
                        writeHeaderAtomic(updated)
                    }
                    syncMonotonicLockoutAnchor(updated, nowMs)
                    markHeaderBoundOnThisDevice()
                },
            )
            dek
        }
        // 若当前已处于主密码解锁态且仍在同一次前台会话，保持主密码解锁态并刷新内存副本；否则立即清零不留明文 DEK。
        val keepPrimaryUnlocked = synchronized(sessionLock) { activeMode == VaultMode.PRIMARY }
        if (keepPrimaryUnlocked && hostForeground && backgroundEpoch.get() == startBgEpoch) {
            setActiveSessionIfForeground(VaultMode.PRIMARY, primaryDek, startBgEpoch)
        } else {
            Arrays.fill(primaryDek, 0.toByte())
        }
        ErrorClassifier.DiagnosticRing.record("vault", "change_pins", "ok")
        return buildStatusMap()
    }

    // =========================================================================
    // Android Keystore KEK_bio + BiometricPrompt
    // =========================================================================

    private fun isBiometricAvailable(): Boolean {
        return try {
            val manager = BiometricManager.from(activity)
            manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                BiometricManager.BIOMETRIC_SUCCESS
        } catch (_: Throwable) {
            false
        }
    }

    private fun handleSetBiometricEnabled(enabled: Boolean, result: MethodChannel.Result) {
        val replied = AtomicBoolean(false)
        executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, result, "bio_toggle", err) }) {
            try {
                // P1-1: 伪装模式下不抛「私密暗室已锁定」穿帮，也不触碰主暗室生物识别密钥。
                val currentMode = synchronized(sessionLock) { activeMode }
                if (currentMode == VaultMode.DECOY) {
                    replySuccessOnce(replied, result, buildStatusMap())
                    return@executeOnVaultPool
                }
                val session = copyActiveDekForMode(VaultMode.PRIMARY)
                    ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault must be unlocked first.")
                val dekCopy = session.first

                if (!enabled) {
                    Arrays.fill(dekCopy, 0.toByte())
                    synchronized(headerLock) {
                        val header = readHeaderOrNull()
                            ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
                        deleteKeystoreBioKey()
                        val updated = VaultCryptoEngine.signHeader(header.copy(biometric = null), integritySigner)
                        storageGate.withSharedAccess {
                            writeHeaderAtomic(updated)
                        }
                    }
                    ErrorClassifier.DiagnosticRing.record("vault", "bio_disable", "ok")
                    replySuccessOnce(replied, result, buildStatusMap())
                    return@executeOnVaultPool
                }

                synchronized(headerLock) {
                    if (readHeaderOrNull() == null) {
                        Arrays.fill(dekCopy, 0.toByte())
                        throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
                    }
                }

                if (!isBiometricAvailable()) {
                    Arrays.fill(dekCopy, 0.toByte())
                    throw VaultException(
                        VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                        "Strong biometric authentication is not available on this device.",
                    )
                }

                bindBiometricKeyWithPrompt(
                    primaryDekCopy = dekCopy,
                    title = "开启生物识别解锁",
                    subtitle = "验证指纹或面容以保护隐私暗室密钥",
                    onSuccess = {
                        executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, result, "bio_enable", err) }) {
                            ErrorClassifier.DiagnosticRing.record("vault", "bio_enable", "ok")
                            replySuccessOnce(replied, result, buildStatusMap())
                        }
                    },
                    onCancelledOrError = { code, message ->
                        ErrorClassifier.DiagnosticRing.record("vault", "bio_enable", code)
                        replyErrorCodeOnce(replied, result, code, message, null)
                    },
                )
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "bio_toggle", error)
            }
        }
    }

    private fun handleUnlockWithBiometric(
        title: String?,
        subtitle: String?,
        channelResult: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        val startBgEpoch = backgroundEpoch.get()
        executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, channelResult, "unlock_bio", err) }) {
            try {
                val (header, bioBlob) = synchronized(headerLock) {
                    val h = readHeaderOrNull()
                        ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
                    val nowMs = System.currentTimeMillis()
                    enforceMonotonicCooldownOrThrow(h, nowMs)
                    // P1-3 + P1-2: 生物识别解锁前置校验防篡改 MAC 与冷却期，彻底杜绝冷却期生物识别绕过。
                    VaultCryptoEngine.checkBiometricUnlockPreconditions(
                        header = h,
                        signer = integritySigner,
                        nowMs = nowMs,
                        allowCrossDeviceMigration = isCrossDeviceMigrationAllowed(),
                        onHeaderUpdated = { penalized ->
                            storageGate.withSharedAccess {
                                writeHeaderAtomic(penalized)
                            }
                            syncMonotonicLockoutAnchor(penalized, nowMs)
                            markHeaderBoundOnThisDevice()
                        },
                    )
                    val blob = h.biometric
                    if (blob == null || !isBiometricAvailable()) {
                        throw VaultException(
                            VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                            "Biometric unlock is not enabled or unavailable.",
                        )
                    }
                    h to blob
                }
                val iv = VaultCryptoEngine.decodeBase64(bioBlob.ivBase64)
                val wrappedDek = VaultCryptoEngine.decodeBase64(bioBlob.wrappedBase64)
                val decryptCipher = try {
                    initBiometricDecryptCipher(iv)
                } catch (invalidated: KeyPermanentlyInvalidatedException) {
                    clearInvalidatedBiometricKey(header)
                    throw VaultException(
                        VaultCryptoEngine.ERR_BIOMETRIC_INVALIDATED,
                        "Biometric enrollment changed; please unlock with PIN.",
                        cause = invalidated,
                    )
                } catch (unrecoverable: UnrecoverableKeyException) {
                    clearInvalidatedBiometricKey(header)
                    throw VaultException(
                        VaultCryptoEngine.ERR_BIOMETRIC_INVALIDATED,
                        "Biometric key invalidated; please unlock with PIN.",
                        cause = unrecoverable,
                    )
                }

                runOnMainThread {
                    if (disposed || !hostForeground || backgroundEpoch.get() != startBgEpoch || activity.isFinishing || activity.isDestroyed) {
                        replyErrorCodeOnce(
                            replied,
                            channelResult,
                            VaultCryptoEngine.ERR_BIOMETRIC_CANCELLED,
                            "Activity is not active for biometric prompt.",
                            null,
                        )
                        return@runOnMainThread
                    }
                    try {
                        cancelActiveBiometricPrompt()
                        val cancelThisPrompt = {
                            replyErrorCodeOnce(
                                replied,
                                channelResult,
                                VaultCryptoEngine.ERR_BIOMETRIC_CANCELLED,
                                "Biometric prompt cancelled.",
                                null,
                            )
                        }
                        val prompt = BiometricPrompt(
                            activity,
                            ContextCompat.getMainExecutor(activity),
                            object : BiometricPrompt.AuthenticationCallback() {
                                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                                    activeBiometricPrompt = null
                                    activeBiometricCancelCallback = null
                                    val authedCipher = result.cryptoObject?.cipher
                                    if (authedCipher == null) {
                                        replyErrorCodeOnce(
                                            replied,
                                            channelResult,
                                            VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                                            "Biometric crypto object missing.",
                                            null,
                                        )
                                        return
                                    }
                                    executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, channelResult, "unlock_bio", err) }) {
                                        try {
                                            val plainDek = authedCipher.doFinal(wrappedDek)
                                            if (plainDek.size != VaultCryptoEngine.DEK_SIZE_BYTES) {
                                                Arrays.fill(plainDek, 0.toByte())
                                                throw VaultException(
                                                    VaultCryptoEngine.ERR_CORRUPT_VAULT,
                                                    "Invalid biometric unwrapped DEK.",
                                                )
                                            }
                                            synchronized(headerLock) {
                                                val currentHeader = readHeaderOrNull() ?: header
                                                val nowMs = System.currentTimeMillis()
                                                val cleared = VaultCryptoEngine.signHeader(
                                                    currentHeader.copy(
                                                        failedAttempts = 0,
                                                        lockoutUntilMs = 0L,
                                                        lastAttemptAtMs = nowMs,
                                                    ),
                                                    integritySigner,
                                                )
                                                storageGate.withSharedAccess {
                                                    writeHeaderAtomic(cleared)
                                                }
                                                syncMonotonicLockoutAnchor(cleared, nowMs)
                                            }
                                            setActiveSessionIfForeground(VaultMode.PRIMARY, plainDek, startBgEpoch)
                                            ErrorClassifier.DiagnosticRing.record("vault", "unlock_bio", "ok")
                                            replySuccessOnce(replied, channelResult, buildStatusMap())
                                        } catch (error: Throwable) {
                                            replyErrorOnce(replied, channelResult, "unlock_bio", error)
                                        }
                                    }
                                }

                                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                                    activeBiometricPrompt = null
                                    activeBiometricCancelCallback = null
                                    val mappedCode = mapBiometricErrorCode(errorCode)
                                    ErrorClassifier.DiagnosticRing.record("vault", "unlock_bio", mappedCode)
                                    replyErrorCodeOnce(replied, channelResult, mappedCode, errString.toString(), null)
                                }
                            },
                        )
                        activeBiometricPrompt = prompt
                        activeBiometricCancelCallback = cancelThisPrompt
                        val promptInfo = BiometricPrompt.PromptInfo.Builder()
                            .setTitle(title?.takeIf { it.isNotBlank() } ?: "解锁隐私暗室")
                            .setSubtitle(subtitle?.takeIf { it.isNotBlank() } ?: "验证生物识别以进入主暗室")
                            .setNegativeButtonText("使用密码")
                            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                            .build()
                        prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(decryptCipher))
                    } catch (error: Throwable) {
                        activeBiometricPrompt = null
                        activeBiometricCancelCallback = null
                        replyErrorOnce(replied, channelResult, "unlock_bio", error)
                    }
                }
            } catch (error: Throwable) {
                replyErrorOnce(replied, channelResult, "unlock_bio", error)
            }
        }
    }

    private fun bindBiometricKeyWithPrompt(
        primaryDekCopy: ByteArray,
        title: String,
        subtitle: String,
        onSuccess: () -> Unit,
        onCancelledOrError: (String, String) -> Unit,
    ) {
        val finished = AtomicBoolean(false)
        val finishError: (String, String) -> Unit = { code, message ->
            if (finished.compareAndSet(false, true)) {
                Arrays.fill(primaryDekCopy, 0.toByte())
                onCancelledOrError(code, message)
            }
        }
        val encryptCipher = try {
            createFreshBiometricKeyAndEncryptCipher()
        } catch (error: Throwable) {
            finishError(
                VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                error.message ?: "Failed to initialize biometric key.",
            )
            return
        }

        runOnMainThread {
            if (disposed || !hostForeground || activity.isFinishing || activity.isDestroyed) {
                deleteKeystoreBioKey()
                finishError(
                    VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                    "Activity is not active for biometric binding.",
                )
                return@runOnMainThread
            }
            try {
                cancelActiveBiometricPrompt()
                val cancelThisPrompt = {
                    deleteKeystoreBioKey()
                    finishError(VaultCryptoEngine.ERR_BIOMETRIC_CANCELLED, "Biometric enrollment cancelled.")
                }
                val prompt = BiometricPrompt(
                    activity,
                    ContextCompat.getMainExecutor(activity),
                    object : BiometricPrompt.AuthenticationCallback() {
                        override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                            activeBiometricPrompt = null
                            activeBiometricCancelCallback = null
                            val authedCipher = result.cryptoObject?.cipher
                            if (authedCipher == null) {
                                deleteKeystoreBioKey()
                                finishError(
                                    VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                                    "Missing authenticated cipher for biometric enrollment.",
                                )
                                return
                            }
                            executeOnVaultPool(
                                onRejected = { err ->
                                    finishError(
                                        ErrorClassifier.classify(err, VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE),
                                        err.message ?: "Vault executor stopped.",
                                    )
                                },
                            ) {
                                try {
                                    val wrapped = authedCipher.doFinal(primaryDekCopy)
                                    val iv = authedCipher.iv
                                    synchronized(headerLock) {
                                        val header = readHeaderOrNull()
                                            ?: throw VaultException(
                                                VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED,
                                                "Vault header missing.",
                                            )
                                        val bioBlob = BioWrappedKeyBlob(
                                            ivBase64 = VaultCryptoEngine.encodeBase64(iv),
                                            wrappedBase64 = VaultCryptoEngine.encodeBase64(wrapped),
                                        )
                                        val updated = VaultCryptoEngine.signHeader(
                                            header.copy(biometric = bioBlob),
                                            integritySigner,
                                        )
                                        storageGate.withSharedAccess {
                                            writeHeaderAtomic(updated)
                                        }
                                    }
                                    if (finished.compareAndSet(false, true)) {
                                        Arrays.fill(primaryDekCopy, 0.toByte())
                                        onSuccess()
                                    }
                                } catch (error: Throwable) {
                                    finishError(
                                        ErrorClassifier.classify(error, VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE),
                                        error.message ?: "Failed to save biometric key.",
                                    )
                                } finally {
                                    Arrays.fill(primaryDekCopy, 0.toByte())
                                }
                            }
                        }

                        override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                            activeBiometricPrompt = null
                            activeBiometricCancelCallback = null
                            deleteKeystoreBioKey()
                            finishError(mapBiometricErrorCode(errorCode), errString.toString())
                        }
                    },
                )
                activeBiometricPrompt = prompt
                activeBiometricCancelCallback = cancelThisPrompt
                val promptInfo = BiometricPrompt.PromptInfo.Builder()
                    .setTitle(title)
                    .setSubtitle(subtitle)
                    .setNegativeButtonText("取消")
                    .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                    .build()
                prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(encryptCipher))
            } catch (error: Throwable) {
                activeBiometricPrompt = null
                activeBiometricCancelCallback = null
                deleteKeystoreBioKey()
                finishError(
                    VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                    error.message ?: "Biometric prompt failed.",
                )
            }
        }
    }

    private fun createFreshBiometricKeyAndEncryptCipher(): Cipher {
        deleteKeystoreBioKey()
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        val builder = KeyGenParameterSpec.Builder(
            BIO_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setRandomizedEncryptionRequired(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            builder.setInvalidatedByBiometricEnrollment(true)
        }
        keyGenerator.init(builder.build())
        val secretKey = keyGenerator.generateKey()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey)
        return cipher
    }

    private fun initBiometricDecryptCipher(iv: ByteArray): Cipher {
        val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        val secretKey = keyStore.getKey(BIO_KEY_ALIAS, null) as? SecretKey
            ?: throw UnrecoverableKeyException("Biometric Keystore entry missing")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(VaultCryptoEngine.GCM_TAG_BITS, iv))
        return cipher
    }

    private fun clearInvalidatedBiometricKey(header: VaultHeaderData) {
        synchronized(headerLock) {
            deleteKeystoreBioKey()
            try {
                val latest = readHeaderOrNull() ?: header
                val cleaned = VaultCryptoEngine.signHeader(latest.copy(biometric = null), integritySigner)
                storageGate.withSharedAccess {
                    writeHeaderAtomic(cleaned)
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun deleteKeystoreBioKey() {
        try {
            val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
            if (ks.containsAlias(BIO_KEY_ALIAS)) {
                ks.deleteEntry(BIO_KEY_ALIAS)
            }
        } catch (_: Exception) {
        }
    }

    private fun mapBiometricErrorCode(errorCode: Int): String = when (errorCode) {
        BiometricPrompt.ERROR_USER_CANCELED,
        BiometricPrompt.ERROR_NEGATIVE_BUTTON,
        BiometricPrompt.ERROR_CANCELED,
        -> VaultCryptoEngine.ERR_BIOMETRIC_CANCELLED
        else -> VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE
    }

    private fun cancelActiveBiometricPrompt() {
        val cancelCb = activeBiometricCancelCallback
        activeBiometricCancelCallback = null
        try {
            activeBiometricPrompt?.cancelAuthentication()
        } catch (_: Exception) {
        } finally {
            activeBiometricPrompt = null
        }
        try {
            cancelCb?.invoke()
        } catch (_: Exception) {
        }
    }

    // =========================================================================
    // 加密状态文件读写（filesDir/vault_state_<mode>.enc）
    // =========================================================================

    private fun handleReadVaultState(): String? {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val raw = storageGate.withSharedAccess {
                val stateFile = stateFileForMode(mode)
                if (!stateFile.isFile) null else stateFile.readBytes()
            } ?: return null
            ensureSessionUnchanged(epoch)
            val json = try {
                VaultCryptoEngine.decryptVaultState(raw, dek, mode)
            } catch (error: AEADBadTagException) {
                throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Vault state integrity check failed.", cause = error)
            }
            ensureSessionUnchanged(epoch)
            ErrorClassifier.DiagnosticRing.record("vault", "read_state", "ok")
            return json
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleWriteVaultState(json: String?): Boolean {
        val content = json ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "State JSON is required.")
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val encrypted = VaultCryptoEngine.encryptVaultState(content, dek, mode)
            ensureSessionUnchanged(epoch)
            storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + encrypted.size.toLong())
                ensureSessionUnchanged(epoch)
                writeBytesAtomic(stateFileForMode(mode), encrypted)
            }
            ErrorClassifier.DiagnosticRing.record("vault", "write_state", "ok")
            return true
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    // =========================================================================
    // WYVM 媒体加解密、删除与零明文落盘内存解码
    // =========================================================================

    private fun handleEncryptFileIntoVault(
        sourcePath: String?,
        deleteSource: Boolean,
    ): Map<String, Any> {
        val cleanPath = sourcePath?.trim().orEmpty()
        if (cleanPath.isEmpty()) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "sourcePath is required.")
        }
        val sourceFile = validateReadableSourceFile(cleanPath)
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val sourceSize = sourceFile.length()
            val expectedOutBytes = VaultCryptoEngine.expectedWyvmEncryptedSize(
                sourceSize,
                VaultCryptoEngine.WYVM_DEFAULT_CHUNK_SIZE,
            )
            val vaultFileName = "${UUID.randomUUID()}.wyvm"
            val destFile = File(mediaDirForMode(mode), vaultFileName)
            var sourceSha256: String? = null
            val plainSize = storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + expectedOutBytes)
                ensureSessionUnchanged(epoch)
                VaultCryptoEngine.encryptFileToWyvm(
                    sourceFile = sourceFile,
                    destFile = destFile,
                    dek = dek,
                    chunkSize = VaultCryptoEngine.WYVM_DEFAULT_CHUNK_SIZE,
                    atomicRename = ::androidAtomicRename,
                    onSourceSha256 = { sha -> sourceSha256 = sha },
                )
            }
            // P0-N04: 加密入暗室后同步清除该源图在 cacheDir/thumb_cache/ 与 thumb_pyramid_v11/ 的明文缩略图及桌面小组件缓存缩略图。
            sourceSha256?.let { sha ->
                VaultCryptoEngine.evictThumbnailsForSha256(appContext.cacheDir, sha)
            }
            VaultAndroidCompat.evictWidgetThumbForSourcePath(appContext, sourceFile.absolutePath)
            if (deleteSource) {
                sourceFile.delete()
            }
            ErrorClassifier.DiagnosticRing.record("vault", "encrypt", "ok")
            return mapOf(
                "vaultFileName" to vaultFileName,
                "fileSizeBytes" to plainSize,
            )
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleDecryptFileFromVault(
        vaultFileName: String?,
        targetDir: String?,
        targetExtension: String?,
        deleteVaultFile: Boolean,
    ): Map<String, Any> {
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        if (!VaultCryptoEngine.isAllowedRestoreTargetDir(targetDir)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Unsupported restore targetDir.")
        }
        val safeName = vaultFileName!!
        val safeTargetDir = targetDir!!
        val safeExt = VaultCryptoEngine.sanitizeRestoreExtension(targetExtension, safeTargetDir)
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val wyvmFile = resolveVaultMediaFile(mode, safeName)
            if (!wyvmFile.isFile) {
                throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault media file not found.")
            }
            val header = readWyvmHeaderOnly(wyvmFile)
            val restoreDir = File(filesDir, safeTargetDir).apply { mkdirs() }
            val destFile = File(restoreDir, "${UUID.randomUUID()}.$safeExt")
            val restoredBytes = storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + header.plainSize)
                ensureSessionUnchanged(epoch)
                try {
                    VaultCryptoEngine.decryptWyvmToFile(
                        sourceWyvmFile = wyvmFile,
                        destFile = destFile,
                        dek = dek,
                        atomicRename = ::androidAtomicRename,
                    )
                } catch (error: AEADBadTagException) {
                    throw VaultException(
                        VaultCryptoEngine.ERR_CORRUPT_VAULT,
                        "Vault media authentication failed.",
                        cause = error,
                    )
                }
            }
            if (deleteVaultFile) {
                wyvmFile.delete()
            }
            ErrorClassifier.DiagnosticRing.record("vault", "decrypt", "ok")
            return mapOf(
                "restoredPath" to destFile.absolutePath,
                "fileSizeBytes" to restoredBytes,
            )
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleDeleteVaultMedia(vaultFileName: String?): Boolean {
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        val (dek, mode, _) = copyActiveUnlockedSession()
        try {
            val file = resolveVaultMediaFile(mode, vaultFileName!!)
            return storageGate.withSharedAccess {
                if (!file.isFile) false else file.delete()
            }
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    // =========================================================================
    // V9.0 暗室留声语音 AES-256-GCM 同步加密迁移、受控临时解密与彻底抹除
    // =========================================================================

    /**
     * 将公开 `filesDir/user_voice/<voiceFileName>` 加密移入暗室当前分舱，
     * 加密落盘后立即抹除公开明文，杜绝 `user_voice/` 残留。
     */
    fun encryptVoiceToVault(
        voiceFileName: String,
        vaultId: String,
        deleteSource: Boolean = true,
    ): Map<String, Any> {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val vaultFileName = storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + VaultCryptoEngine.MAX_VOICE_FILE_BYTES.toLong())
                ensureSessionUnchanged(epoch)
                VaultCryptoEngine.encryptVoiceToVault(
                    filesDir = filesDir,
                    mode = mode,
                    dek = dek,
                    voiceFileName = voiceFileName,
                    vaultId = vaultId,
                    deleteSource = deleteSource,
                    atomicRename = ::androidAtomicRename,
                )
            }
            ErrorClassifier.DiagnosticRing.record("vault", "encrypt_voice", "ok")
            return mapOf(
                "ok" to true,
                "vaultFileName" to vaultFileName,
                "vaultId" to vaultId,
            )
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    /**
     * 将暗室语音密文解密还原回公开 `filesDir/user_voice/<voiceFileName>`，默认同步删除原密文。
     */
    fun decryptVoiceFromVaultToPublic(
        vaultId: String,
        voiceFileName: String,
        deleteVaultFile: Boolean = true,
    ): Map<String, Any> {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val restoredFile = storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + VaultCryptoEngine.MAX_VOICE_FILE_BYTES.toLong())
                ensureSessionUnchanged(epoch)
                VaultCryptoEngine.decryptVoiceFromVaultToPublic(
                    filesDir = filesDir,
                    mode = mode,
                    dek = dek,
                    vaultId = vaultId,
                    voiceFileName = voiceFileName,
                    deleteVaultFile = deleteVaultFile,
                    atomicRename = ::androidAtomicRename,
                )
            }
            ErrorClassifier.DiagnosticRing.record("vault", "decrypt_voice", "ok")
            return mapOf(
                "ok" to true,
                "voiceFileName" to restoredFile.name,
                "restoredPath" to restoredFile.absolutePath,
                "fileSizeBytes" to restoredFile.length(),
            )
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    /**
     * 零明文落盘打开暗室语音流式 `VaultMediaDataSource`（供 `VoiceNoteController` 通过 `MediaPlayer.setDataSource(MediaDataSource)` 直接播放）。
     * 严禁在 `cacheDir` 写入任何临时明文 `.m4a`；调用方负责在使用完毕或锁暗室时 `close()`。
     */
    fun openVaultVoiceDataSource(vaultId: String): VaultMediaDataSource {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val vaultVoiceName = VaultCryptoEngine.resolveVaultVoiceFileName(vaultId)
            return storageGate.withSharedAccess {
                ensureSessionUnchanged(epoch)
                val vaultDir = mediaDirForMode(mode).canonicalFile
                val sourceWyvm = File(vaultDir, vaultVoiceName).canonicalFile
                if (sourceWyvm.parentFile != vaultDir || !sourceWyvm.isFile) {
                    throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault voice ciphertext not found.")
                }
                VaultMediaDataSource(sourceWyvm, dek, maxCachedChunks = 2)
            }
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    /**
     * 受控解密暗室语音至 `cacheDir/vault_voice_tmp/` 供降级路径瞬态播放（受 `storageGate.withSharedAccess` 保护）。
     */
    fun decryptVoiceToTempForPlayback(
        vaultId: String,
        cacheDir: File = appContext.cacheDir,
    ): File {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            ensureSessionUnchanged(epoch)
            val tempFile = storageGate.withSharedAccess {
                ensureSessionUnchanged(epoch)
                VaultCryptoEngine.decryptVoiceToTempForPlayback(
                    filesDir = filesDir,
                    mode = mode,
                    dek = dek,
                    vaultId = vaultId,
                    cacheDir = cacheDir,
                    atomicRename = ::androidAtomicRename,
                )
            }
            if (disposed || sessionEpoch.get() != epoch) {
                VaultCryptoEngine.secureDeletePlainFile(tempFile)
                throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault locked during voice decryption.")
            }
            return tempFile
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    /** 立即覆写并清空 `cacheDir/vault_voice_tmp/` 下全部临时解密语音明文。 */
    fun purgeVaultVoiceTemp(cacheDir: File = appContext.cacheDir): Int =
        VaultCryptoEngine.purgeVaultVoiceTemp(cacheDir)

    /** 删除暗室当前分舱内指定 `vaultId` 对应的语音密文文件。 */
    fun deleteVaultVoice(vaultId: String): Boolean {
        val (dek, mode, _) = copyActiveUnlockedSession()
        try {
            return storageGate.withSharedAccess {
                VaultCryptoEngine.deleteVaultVoice(filesDir, mode, vaultId)
            }
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    // =========================================================================
    // 可恢复暗室移入/移出事务日志与确定性私有暂存（阶段 2）
    // =========================================================================

    private fun handleBeginTransferJournal(
        opId: String?,
        direction: String?,
        requestedMode: String?,
        rawItemIds: Any?,
        phase: String?,
    ): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val safeDirection = VaultTransferJournalEngine.validateDirection(direction)
        val safePhase = VaultTransferJournalEngine.validatePhase(phase ?: VaultTransferJournalEngine.PHASE_STAGING)
        val itemIds = parseOptionalStringList(rawItemIds, "itemIds") ?: emptyList()

        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            VaultTransferJournalEngine.requireUnlockedModeMatch(mode, requestedMode)
            val ok = storageGate.withSharedAccess {
                synchronized(journalLock) {
                    ensureSessionUnchanged(epoch)
                    ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = filesDir,
                        opId = safeOpId,
                        direction = safeDirection,
                        activeMode = mode,
                        requestedMode = requestedMode,
                        itemIds = itemIds,
                        phase = safePhase,
                        nowMs = System.currentTimeMillis(),
                        atomicRename = ::androidAtomicRename,
                    )
                }
            }
            ErrorClassifier.DiagnosticRing.record("vault", "journal_begin", "ok")
            return ok
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleUpdateTransferJournal(
        opId: String?,
        phase: String?,
        rawStagingPaths: Any?,
        rawCleanupPaths: Any?,
    ): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val safePhase = VaultTransferJournalEngine.validatePhase(phase)
        val stagingPaths = parseOptionalStringList(rawStagingPaths, "stagingPaths")
        val cleanupPaths = parseOptionalStringList(rawCleanupPaths, "cleanupPaths")

        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val updated = storageGate.withSharedAccess {
                synchronized(journalLock) {
                    ensureSessionUnchanged(epoch)
                    ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
                    VaultTransferJournalEngine.updateJournal(
                        filesDir = filesDir,
                        opId = safeOpId,
                        activeMode = mode,
                        phase = safePhase,
                        stagingPaths = stagingPaths,
                        cleanupPaths = cleanupPaths,
                        nowMs = System.currentTimeMillis(),
                        atomicRename = ::androidAtomicRename,
                    )
                }
            }
            ErrorClassifier.DiagnosticRing.record("vault", "journal_update", "ok")
            return updated
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleReadTransferJournals(): List<Map<String, Any>> {
        val entries = storageGate.withSharedAccess {
            synchronized(journalLock) {
                VaultTransferJournalEngine.readJournals(filesDir)
            }
        }
        ErrorClassifier.DiagnosticRing.record("vault", "journal_read", "ok")
        return entries.map { it.toMap() }
    }

    private fun handleCompleteTransferJournal(opId: String?): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val currentMode = synchronized(sessionLock) { activeMode }
        val removed = storageGate.withSharedAccess {
            synchronized(journalLock) {
                VaultTransferJournalEngine.completeJournal(
                    filesDir = filesDir,
                    opId = safeOpId,
                    activeMode = currentMode,
                    atomicRename = ::androidAtomicRename,
                )
            }
        }
        ErrorClassifier.DiagnosticRing.record("vault", "journal_complete", "ok")
        return removed
    }

    private fun handleStageEncryptFileIntoVault(
        opId: String?,
        photoId: String?,
        role: String?,
        sourcePath: String?,
    ): Map<String, Any> {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val safePhotoId = VaultTransferJournalEngine.validatePhotoId(photoId)
        val safeRole = VaultTransferJournalEngine.validateRole(role)
        val cleanPath = sourcePath?.trim().orEmpty()
        if (cleanPath.isEmpty()) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "sourcePath is required.")
        }
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val staged = storageGate.withSharedAccess {
                VaultTransferJournalEngine.stageEncryptFile(
                    filesDir = filesDir,
                    opId = safeOpId,
                    photoId = safePhotoId,
                    role = safeRole,
                    sourceFile = File(cleanPath),
                    dek = dek,
                    mode = mode,
                    ensureSpace = ::ensureFreeSpace,
                    onBeforeWrite = { ensureSessionUnchanged(epoch) },
                    atomicRename = ::androidAtomicRename,
                )
            }
            VaultAndroidCompat.evictWidgetThumbForSourcePath(appContext, cleanPath)
            ErrorClassifier.DiagnosticRing.record("vault", "stage_encrypt", "ok")
            return staged.toMap()
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handlePublishStagedVaultFiles(
        opId: String?,
        rawVaultFileNames: Any?,
    ): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val vaultFileNames = parseOptionalStringList(rawVaultFileNames, "vaultFileNames")
            ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "vaultFileNames is required.")
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            var widgetCleanupPaths: List<String> = emptyList()
            val ok = storageGate.withSharedAccess {
                synchronized(journalLock) {
                    ensureSessionUnchanged(epoch)
                    widgetCleanupPaths = try {
                        VaultTransferJournalEngine.readJournals(filesDir)
                            .firstOrNull { it.opId == safeOpId }
                            ?.cleanupPaths
                            ?: emptyList()
                    } catch (_: Throwable) {
                        emptyList()
                    }
                    VaultTransferJournalEngine.publishStagedVaultFiles(
                        filesDir = filesDir,
                        opId = safeOpId,
                        mode = mode,
                        vaultFileNames = vaultFileNames,
                        atomicRename = ::androidAtomicRename,
                        cacheDir = appContext.cacheDir,
                    )
                }
            }
            for (path in widgetCleanupPaths) {
                VaultAndroidCompat.evictWidgetThumbForSourcePath(appContext, path)
            }
            ErrorClassifier.DiagnosticRing.record("vault", "publish_staged", "ok")
            return ok
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleCleanupStagedTransferFiles(opId: String?): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val currentMode = synchronized(sessionLock) { activeMode }
        val cleaned = storageGate.withSharedAccess {
            synchronized(journalLock) {
                VaultTransferJournalEngine.cleanupStagingForOp(
                    filesDir = filesDir,
                    opId = safeOpId,
                    activeMode = currentMode,
                )
            }
        }
        ErrorClassifier.DiagnosticRing.record("vault", "cleanup_staged", "ok")
        return cleaned
    }

    private fun handleStageDecryptFileFromVault(
        opId: String?,
        photoId: String?,
        role: String?,
        vaultFileName: String?,
        targetDir: String?,
        targetExtension: String?,
    ): Map<String, Any> {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val safePhotoId = VaultTransferJournalEngine.validatePhotoId(photoId)
        val safeRole = VaultTransferJournalEngine.validateRole(role)
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        if (!VaultCryptoEngine.isAllowedRestoreTargetDir(targetDir)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Unsupported restore targetDir.")
        }
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val staged = storageGate.withSharedAccess {
                VaultTransferJournalEngine.stageDecryptFile(
                    filesDir = filesDir,
                    opId = safeOpId,
                    photoId = safePhotoId,
                    role = safeRole,
                    vaultFileName = vaultFileName!!,
                    targetDir = targetDir!!,
                    targetExtension = targetExtension,
                    dek = dek,
                    mode = mode,
                    ensureSpace = ::ensureFreeSpace,
                    onBeforeWrite = { ensureSessionUnchanged(epoch) },
                    atomicRename = ::androidAtomicRename,
                )
            }
            ErrorClassifier.DiagnosticRing.record("vault", "stage_decrypt", "ok")
            return staged.toMap()
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleCommitStagedRestoredFiles(
        opId: String?,
        rawFiles: Any?,
    ): List<String> {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val filePairs = parseCommitFilePairs(rawFiles)
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val committed = storageGate.withSharedAccess {
                synchronized(journalLock) {
                    ensureSessionUnchanged(epoch)
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = filesDir,
                        opId = safeOpId,
                        activeMode = mode,
                        filePairs = filePairs,
                        atomicRename = ::androidAtomicRename,
                    )
                }
            }
            ErrorClassifier.DiagnosticRing.record("vault", "commit_restored", "ok")
            return committed
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun parseOptionalStringList(raw: Any?, key: String): List<String>? {
        if (raw == null) return null
        if (raw !is List<*>) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "$key must be a list of strings.")
        }
        return raw.map { item ->
            (item as? String)
                ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "$key must contain only strings.")
        }
    }

    private fun parseCommitFilePairs(raw: Any?): List<Pair<String, String>> {
        if (raw == null || raw !is List<*>) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "files must be a list.")
        }
        return raw.map { item ->
            val map = item as? Map<*, *>
                ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "files entries must be maps.")
            val stagedPath = (map["stagedPath"] as? String)?.trim().orEmpty()
            val targetPath = (map["targetPath"] as? String)?.trim().orEmpty()
            if (stagedPath.isEmpty() || targetPath.isEmpty()) {
                throw VaultException(
                    VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                    "Each commit file entry requires stagedPath and targetPath.",
                )
            }
            stagedPath to targetPath
        }
    }

    /**
     * 全内存解密暗室图片：严禁任何明文落盘！
     * - 若 `allowAnimated == true` 且文件明文 `<= 12MB` 且头部为 GIF/动画 WebP，原样返回明文字节；
     * - 否则按 `maxDimension` 降采样、校正 EXIF 旋转并压缩为严格 `< 750KB` 的 JPEG 返回。
     */
    private fun handleReadVaultImageBytes(
        vaultFileName: String?,
        maxDimension: Int?,
        allowAnimated: Boolean,
    ): ByteArray {
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        val targetMaxEdge = (maxDimension ?: DEFAULT_MAX_IMAGE_DIMENSION)
            .coerceIn(MIN_IMAGE_DIMENSION, MAX_IMAGE_DIMENSION)
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            return storageGate.withSharedAccess {
                val wyvmFile = resolveVaultMediaFile(mode, vaultFileName!!)
                if (!wyvmFile.isFile) {
                    throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault image file not found.")
                }
                WyvmRandomAccessReader(wyvmFile, dek, maxCachedChunks = 2).use { reader ->
                    ensureSessionUnchanged(epoch)
                    val plainSize = reader.size
                    if (plainSize <= 0L) {
                        throw VaultException(ErrorClassifier.CODE_DECODE_FAILED, "Vault image is empty.")
                    }

                    // 1. 若允许动图且明文 <= 12MB，检查首块魔数判断是否透传 GIF / 动画 WebP 原字节。
                    if (allowAnimated && plainSize <= VaultCryptoEngine.MAX_ANIMATED_PASSTHROUGH_BYTES) {
                        val probeLen = minOf(plainSize, 256L).toInt()
                        val probe = ByteArray(probeLen)
                        val isAnimated = try {
                            val read = reader.readAt(0L, probe, 0, probeLen)
                            read > 0 && VaultCryptoEngine.isAnimatedImageHeader(probe, read)
                        } finally {
                            Arrays.fill(probe, 0.toByte())
                        }
                        if (isAnimated) {
                            val fullBytes = ByteArray(plainSize.toInt())
                            var pos = 0
                            while (pos < fullBytes.size) {
                                ensureSessionUnchanged(epoch)
                                val n = reader.readAt(pos.toLong(), fullBytes, pos, fullBytes.size - pos)
                                if (n <= 0) {
                                    Arrays.fill(fullBytes, 0.toByte())
                                    throw AEADBadTagException("Truncated animated vault image")
                                }
                                pos += n
                            }
                            ensureSessionUnchanged(epoch)
                            return@withSharedAccess fullBytes
                        }
                    }

                    // 2. 静图或超 12MB 动图降级：通过 WyvmInputStream 零落盘内存降采样 + EXIF 旋转 + JPEG <750KB。
                    val stream = WyvmInputStream(reader)
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeStream(stream, null, bounds)
                    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                        throw VaultException(ErrorClassifier.CODE_DECODE_FAILED, "Failed to decode vault image bounds.")
                    }

                    val orientation = try {
                        stream.seekToStart()
                        ExifInterface(stream).getAttributeInt(
                            ExifInterface.TAG_ORIENTATION,
                            ExifInterface.ORIENTATION_NORMAL,
                        )
                    } catch (_: Exception) {
                        ExifInterface.ORIENTATION_NORMAL
                    }

                    val sampleSize = computeInSampleSize(bounds.outWidth, bounds.outHeight, targetMaxEdge)
                    stream.seekToStart()
                    val decodeOpts = BitmapFactory.Options().apply {
                        inSampleSize = sampleSize
                        inPreferredConfig = Bitmap.Config.ARGB_8888
                    }
                    var bitmap = BitmapFactory.decodeStream(stream, null, decodeOpts)
                        ?: throw VaultException(ErrorClassifier.CODE_DECODE_FAILED, "Failed to decode vault bitmap.")

                    try {
                        ensureSessionUnchanged(epoch)
                        bitmap = applyExifOrientation(bitmap, orientation)
                        bitmap = scaleDownIfNeeded(bitmap, targetMaxEdge)
                        ensureSessionUnchanged(epoch)
                        compressBitmapUnderBudget(bitmap, VaultCryptoEngine.MAX_STILL_IMAGE_BYTES)
                    } finally {
                        if (!bitmap.isRecycled) {
                            bitmap.recycle()
                        }
                    }
                }
            }
        } catch (error: AEADBadTagException) {
            throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Vault image authentication failed.", cause = error)
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun computeInSampleSize(width: Int, height: Int, targetMaxEdge: Int): Int {
        var sample = 1
        var longest = maxOf(width, height)
        while (longest / 2 >= targetMaxEdge) {
            sample *= 2
            longest /= 2
        }
        return sample.coerceAtLeast(1)
    }

    private fun applyExifOrientation(source: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.preScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.preScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.preScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.preScale(-1f, 1f)
            }
            else -> return source
        }
        val transformed = Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
        if (transformed !== source) {
            source.recycle()
        }
        return transformed
    }

    private fun scaleDownIfNeeded(source: Bitmap, maxEdge: Int): Bitmap {
        val longest = maxOf(source.width, source.height)
        if (longest <= maxEdge) return source
        val scale = maxEdge.toFloat() / longest.toFloat()
        val targetW = (source.width * scale).toInt().coerceAtLeast(1)
        val targetH = (source.height * scale).toInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(source, targetW, targetH, true)
        if (scaled !== source) {
            source.recycle()
        }
        return scaled
    }

    private fun compressBitmapUnderBudget(source: Bitmap, maxBytes: Int): ByteArray {
        val qualities = intArrayOf(88, 82, 74, 66, 56)
        var current = source
        var ownsCurrent = false
        try {
            for (scaleRound in 0..3) {
                for (q in qualities) {
                    val baos = ByteArrayOutputStream(64 * 1024)
                    current.compress(Bitmap.CompressFormat.JPEG, q, baos)
                    val bytes = baos.toByteArray()
                    if (bytes.size < maxBytes) {
                        return bytes
                    }
                }
                val nextW = (current.width * 0.75f).toInt().coerceAtLeast(64)
                val nextH = (current.height * 0.75f).toInt().coerceAtLeast(64)
                if (nextW == current.width && nextH == current.height) break
                val smaller = Bitmap.createScaledBitmap(current, nextW, nextH, true)
                if (ownsCurrent && smaller !== current && !current.isRecycled) {
                    current.recycle()
                }
                current = smaller
                ownsCurrent = (smaller !== source)
            }
            val fallback = ByteArrayOutputStream(32 * 1024)
            current.compress(Bitmap.CompressFormat.JPEG, 50, fallback)
            return fallback.toByteArray()
        } finally {
            if (ownsCurrent && !current.isRecycled) {
                current.recycle()
            }
        }
    }

    // =========================================================================
    // 零明文落盘暗室音视频流式播放（VaultMediaDataSource + MediaPlayer）
    // =========================================================================

    private fun handleOpenVaultVideo(
        vaultFileName: String?,
        muted: Boolean,
        looping: Boolean,
        result: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.", null)
            return
        }
        val registry = textureRegistry
        if (registry == null) {
            replyErrorCodeOnce(replied, result, ErrorClassifier.CODE_IO_ERROR, "TextureRegistry unavailable.", null)
            return
        }

        executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, result, "video_open", err) }) {
            val (dek, mode, epoch) = try {
                copyActiveUnlockedSession()
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "video_open", error)
                return@executeOnVaultPool
            }

            var metaWidth = 0
            var metaHeight = 0
            var metaDurationMs = 0
            var playerDataSource: VaultMediaDataSource? = null
            try {
                storageGate.withSharedAccess {
                    val wyvmFile = resolveVaultMediaFile(mode, vaultFileName!!)
                    if (!wyvmFile.isFile) {
                        throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault video file not found.")
                    }

                    // 在后台线程用独立 VaultMediaDataSource 读取旋转和尺寸元数据，绝不阻塞主线程。
                    val probeSource = VaultMediaDataSource(wyvmFile, dek, maxCachedChunks = 2)
                    val retriever = MediaMetadataRetriever()
                    try {
                        retriever.setDataSource(probeSource)
                        val rawW = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
                        val rawH = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
                        val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
                        metaDurationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toIntOrNull() ?: 0
                        if (rotation == 90 || rotation == 270) {
                            metaWidth = rawH
                            metaHeight = rawW
                        } else {
                            metaWidth = rawW
                            metaHeight = rawH
                        }
                    } catch (_: Exception) {
                    } finally {
                        try {
                            retriever.release()
                        } catch (_: Exception) {
                        }
                        probeSource.close()
                    }

                    ensureSessionUnchanged(epoch)
                    playerDataSource = VaultMediaDataSource(wyvmFile, dek, maxCachedChunks = 4)
                }
            } catch (error: Throwable) {
                playerDataSource?.close()
                replyErrorOnce(replied, result, "video_open", error)
                return@executeOnVaultPool
            } finally {
                Arrays.fill(dek, 0.toByte())
            }

            val readyDataSource = playerDataSource ?: run {
                replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault video source unavailable.", null)
                return@executeOnVaultPool
            }
            runOnMainThread {
                if (disposed || sessionEpoch.get() != epoch) {
                    readyDataSource.close()
                    replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault locked during video open.", null)
                    return@runOnMainThread
                }
                releaseVideoSessionLocked("Superseded by a newer vault video open request")

                var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
                var surface: Surface? = null
                var mediaPlayer: MediaPlayer? = null
                try {
                    textureEntry = registry.createSurfaceTexture()
                    surface = Surface(textureEntry.surfaceTexture())
                    mediaPlayer = MediaPlayer()

                    val session = VideoPlayerSession(
                        textureEntry = textureEntry,
                        surface = surface,
                        mediaPlayer = mediaPlayer,
                        dataSource = readyDataSource,
                        muted = muted,
                        pendingPrepareResult = result,
                    )
                    session.displayWidth = metaWidth
                    session.displayHeight = metaHeight
                    session.durationMs = metaDurationMs
                    activeVideoSession = session

                    mediaPlayer.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build(),
                    )
                    mediaPlayer.setSurface(surface)
                    mediaPlayer.isLooping = looping
                    applyPlayerVolume(mediaPlayer, muted)

                    mediaPlayer.setOnPreparedListener { mp ->
                        if (activeVideoSession !== session || session.disposed || sessionEpoch.get() != epoch) {
                            if (session.prepareReplied.compareAndSet(false, true)) {
                                val pending = session.pendingPrepareResult
                                session.pendingPrepareResult = null
                                if (activeVideoSession === session) {
                                    activeVideoSession = null
                                }
                                releaseVideoSessionResources(session)
                                if (replied.compareAndSet(false, true)) {
                                    pending?.error(
                                        VaultCryptoEngine.ERR_VAULT_LOCKED,
                                        "Vault session changed during video prepare.",
                                        null,
                                    )
                                }
                            }
                            return@setOnPreparedListener
                        }
                        session.prepared = true
                        applyPlayerVolume(mp, session.muted)
                        if (session.displayWidth <= 0 || session.displayHeight <= 0) {
                            session.displayWidth = mp.videoWidth.coerceAtLeast(0)
                            session.displayHeight = mp.videoHeight.coerceAtLeast(0)
                        }
                        if (session.durationMs <= 0) {
                            session.durationMs = safeDuration(mp)
                        }
                        if (session.prepareReplied.compareAndSet(false, true)) {
                            val pending = session.pendingPrepareResult
                            session.pendingPrepareResult = null
                            if (replied.compareAndSet(false, true)) {
                                ErrorClassifier.DiagnosticRing.record("vault", "video_open", "ok")
                                pending?.success(
                                    mapOf(
                                        "textureId" to session.textureId,
                                        "width" to session.displayWidth,
                                        "height" to session.displayHeight,
                                        "durationMs" to session.durationMs,
                                    ),
                                )
                            }
                        }
                    }

                    mediaPlayer.setOnErrorListener { _, what, extra ->
                        if (activeVideoSession !== session || session.disposed) return@setOnErrorListener true
                        ErrorClassifier.DiagnosticRing.record("vault", "video_play", ErrorClassifier.CODE_DECODE_FAILED)
                        if (session.prepareReplied.compareAndSet(false, true)) {
                            val pending = session.pendingPrepareResult
                            session.pendingPrepareResult = null
                            releaseVideoSessionResources(session)
                            if (activeVideoSession === session) {
                                activeVideoSession = null
                            }
                            if (replied.compareAndSet(false, true)) {
                                pending?.error(
                                    ErrorClassifier.CODE_DECODE_FAILED,
                                    "Vault video MediaPlayer error (what=$what, extra=$extra)",
                                    null,
                                )
                            }
                        }
                        true
                    }

                    mediaPlayer.setDataSource(readyDataSource)
                    mediaPlayer.prepareAsync()
                } catch (error: Throwable) {
                    val existing = activeVideoSession
                    if (existing != null && existing.mediaPlayer === mediaPlayer) {
                        existing.pendingPrepareResult = null
                        releaseVideoSessionResources(existing)
                        activeVideoSession = null
                    } else {
                        try { mediaPlayer?.reset() } catch (_: Exception) {}
                        try { mediaPlayer?.release() } catch (_: Exception) {}
                        try { surface?.release() } catch (_: Exception) {}
                        try { textureEntry?.release() } catch (_: Exception) {}
                        readyDataSource.close()
                    }
                    replyErrorOnce(replied, result, "video_open", error)
                }
            }
        }
    }

    private fun handlePlayVaultVideo(textureId: Long?): Boolean {
        val session = activeVideoSession ?: return false
        if (session.disposed || !session.prepared) return false
        if (textureId != null && session.textureId != textureId) return false
        return try {
            if (!session.muted) {
                requestVaultAudioFocus()
            }
            applyPlayerVolume(session.mediaPlayer, session.muted)
            if (!session.mediaPlayer.isPlaying) {
                session.mediaPlayer.start()
            }
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handlePauseVaultVideo(textureId: Long?): Boolean {
        val session = activeVideoSession ?: return false
        if (session.disposed || !session.prepared) return false
        if (textureId != null && session.textureId != textureId) return false
        return try {
            if (session.mediaPlayer.isPlaying) {
                session.mediaPlayer.pause()
            }
            maybeAbandonVaultAudioFocusIfSilent()
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handleSetVaultVideoMuted(textureId: Long?, muted: Boolean): Boolean {
        val session = activeVideoSession ?: return false
        if (session.disposed) return false
        if (textureId != null && session.textureId != textureId) return false
        session.muted = muted
        return try {
            if (!muted && session.prepared && session.mediaPlayer.isPlaying) {
                requestVaultAudioFocus()
            }
            applyPlayerVolume(session.mediaPlayer, muted)
            if (muted) {
                maybeAbandonVaultAudioFocusIfSilent()
            }
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handleDisposeVaultVideo(textureId: Long?): Boolean {
        val session = activeVideoSession ?: return false
        if (textureId != null && session.textureId != textureId) return false
        releaseVideoSessionLocked("Disposed by caller")
        maybeAbandonVaultAudioFocusIfSilent()
        return true
    }

    private fun handlePlayVaultAudio(
        vaultFileName: String?,
        looping: Boolean,
        result: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.", null)
            return
        }
        executeOnVaultPool(onRejected = { err -> replyErrorOnce(replied, result, "audio_play", err) }) {
            val (dek, mode, epoch) = try {
                copyActiveUnlockedSession()
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "audio_play", error)
                return@executeOnVaultPool
            }

            val dataSource = try {
                storageGate.withSharedAccess {
                    val wyvmFile = resolveVaultMediaFile(mode, vaultFileName!!)
                    if (!wyvmFile.isFile) {
                        throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault audio file not found.")
                    }
                    ensureSessionUnchanged(epoch)
                    VaultMediaDataSource(wyvmFile, dek, maxCachedChunks = 4)
                }
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "audio_play", error)
                return@executeOnVaultPool
            } finally {
                Arrays.fill(dek, 0.toByte())
            }

            runOnMainThread {
                if (disposed || sessionEpoch.get() != epoch) {
                    dataSource.close()
                    replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault locked during audio open.", null)
                    return@runOnMainThread
                }
                releaseAudioSessionLocked()
                var player: MediaPlayer? = null
                try {
                    player = MediaPlayer()
                    val session = AudioPlayerSession(player, dataSource, result)
                    activeAudioSession = session

                    player.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                            .build(),
                    )
                    player.isLooping = looping
                    player.setOnPreparedListener { mp ->
                        if (activeAudioSession !== session || session.disposed || sessionEpoch.get() != epoch) {
                            if (session.playReplied.compareAndSet(false, true)) {
                                val pending = session.pendingPlayResult
                                session.pendingPlayResult = null
                                if (activeAudioSession === session) {
                                    releaseAudioSessionLocked()
                                }
                                if (replied.compareAndSet(false, true)) {
                                    pending?.success(false)
                                }
                            }
                            return@setOnPreparedListener
                        }
                        try {
                            requestVaultAudioFocus()
                            mp.start()
                            ErrorClassifier.DiagnosticRing.record("vault", "audio_play", "ok")
                            if (session.playReplied.compareAndSet(false, true)) {
                                val pending = session.pendingPlayResult
                                session.pendingPlayResult = null
                                if (replied.compareAndSet(false, true)) {
                                    pending?.success(true)
                                }
                            }
                        } catch (error: Throwable) {
                            session.playReplied.set(true)
                            session.pendingPlayResult = null
                            releaseAudioSessionLocked()
                            replyErrorOnce(replied, result, "audio_play", error)
                        }
                    }
                    VaultAndroidCompat.setOnCompletionListener(player) {
                        if (activeAudioSession === session && !looping) {
                            releaseAudioSessionLocked()
                        }
                    }
                    player.setOnErrorListener { _, what, extra ->
                        if (activeAudioSession !== session || session.disposed) return@setOnErrorListener true
                        session.playReplied.set(true)
                        session.pendingPlayResult = null
                        releaseAudioSessionLocked()
                        replyErrorCodeOnce(
                            replied,
                            result,
                            ErrorClassifier.CODE_DECODE_FAILED,
                            "Vault audio MediaPlayer error (what=$what, extra=$extra)",
                            null,
                        )
                        true
                    }
                    player.setDataSource(dataSource)
                    player.prepareAsync()
                } catch (error: Throwable) {
                    val existing = activeAudioSession
                    if (existing != null && existing.mediaPlayer === player) {
                        existing.playReplied.set(true)
                        existing.pendingPlayResult = null
                        releaseAudioSessionLocked()
                    } else {
                        try { player?.reset() } catch (_: Exception) {}
                        try { player?.release() } catch (_: Exception) {}
                        dataSource.close()
                    }
                    replyErrorOnce(replied, result, "audio_play", error)
                }
            }
        }
    }

    private fun releaseVideoSessionLocked(cancelMessage: String) {
        val session = activeVideoSession ?: return
        activeVideoSession = null
        if (session.prepareReplied.compareAndSet(false, true)) {
            val pending = session.pendingPrepareResult
            session.pendingPrepareResult = null
            pending?.error(ErrorClassifier.CODE_CANCELLED, cancelMessage, null)
        } else {
            session.pendingPrepareResult = null
        }
        releaseVideoSessionResources(session)
    }

    private fun releaseVideoSessionResources(session: VideoPlayerSession) {
        if (session.disposed) return
        session.disposed = true
        try {
            if (session.prepared && session.mediaPlayer.isPlaying) {
                session.mediaPlayer.stop()
            }
        } catch (_: Exception) {
        }
        try { session.mediaPlayer.setSurface(null) } catch (_: Exception) {}
        try { session.mediaPlayer.reset() } catch (_: Exception) {}
        try { session.mediaPlayer.release() } catch (_: Exception) {}
        try { session.surface.release() } catch (_: Exception) {}
        try { session.textureEntry.release() } catch (_: Exception) {}
        session.dataSource.close()
    }

    private fun releaseAudioSessionLocked() {
        val session = activeAudioSession ?: return
        activeAudioSession = null
        // P1-10 / P2-2: 立即结束在途 playVaultAudio 的挂起 Result，绝不让 Dart Future 永久挂起。
        if (session.playReplied.compareAndSet(false, true)) {
            val pending = session.pendingPlayResult
            session.pendingPlayResult = null
            pending?.success(false)
        } else {
            session.pendingPlayResult = null
        }
        if (session.disposed) return
        session.disposed = true
        try {
            if (session.mediaPlayer.isPlaying) {
                session.mediaPlayer.stop()
            }
        } catch (_: Exception) {
        }
        try { session.mediaPlayer.reset() } catch (_: Exception) {}
        try { session.mediaPlayer.release() } catch (_: Exception) {}
        session.dataSource.close()
        maybeAbandonVaultAudioFocusIfSilent()
    }

    private fun pauseActiveVaultPlaybackForFocusOrPause() {
        val video = activeVideoSession
        if (video != null && !video.disposed && video.prepared) {
            try {
                if (video.mediaPlayer.isPlaying) {
                    video.mediaPlayer.pause()
                }
            } catch (_: Exception) {
            }
        }
        val audio = activeAudioSession
        if (audio != null && !audio.disposed) {
            try {
                if (audio.mediaPlayer.isPlaying) {
                    audio.mediaPlayer.pause()
                }
            } catch (_: Exception) {
            }
        }
        abandonVaultAudioFocus()
    }

    private fun requestVaultAudioFocus() {
        vaultAudioFocusBridge.requestFocus()
    }

    private fun abandonVaultAudioFocus() {
        vaultAudioFocusBridge.abandonFocus()
    }

    private fun maybeAbandonVaultAudioFocusIfSilent() {
        val videoAudible = try {
            val v = activeVideoSession
            v != null && !v.disposed && v.prepared && !v.muted && v.mediaPlayer.isPlaying
        } catch (_: Exception) {
            false
        }
        val audioPlaying = try {
            val a = activeAudioSession
            a != null && !a.disposed && a.mediaPlayer.isPlaying
        } catch (_: Exception) {
            false
        }
        if (!videoAudible && !audioPlaying) {
            abandonVaultAudioFocus()
        }
    }

    private fun scheduleAsyncPurgeVaultVoiceTemp() {
        try {
            tempPurgeExecutor.execute {
                try {
                    purgeVaultVoiceTemp(appContext.cacheDir)
                } catch (_: Exception) {
                }
            }
        } catch (_: Throwable) {
            try {
                purgeVaultVoiceTemp(appContext.cacheDir)
            } catch (_: Exception) {
            }
        }
    }

    private fun applyPlayerVolume(player: MediaPlayer, muted: Boolean) {
        val vol = if (muted) 0f else 1f
        player.setVolume(vol, vol)
    }

    private fun safeDuration(player: MediaPlayer): Int = try {
        player.duration.coerceAtLeast(0)
    } catch (_: IllegalStateException) {
        0
    }

    // =========================================================================
    // 内部会话管理、文件系统安全与线程辅助
    // =========================================================================

    private fun setActiveSession(mode: VaultMode, newDek: ByteArray) {
        synchronized(sessionLock) {
            activeDek?.let { Arrays.fill(it, 0.toByte()) }
            activeDek = newDek
            activeMode = mode
            sessionEpoch.incrementAndGet()
        }
        syncScreenSecureFlagOnMainThread()
    }

    /** 仅当宿主持有同一次前台会话且未切后台/未销毁时写入内存 DEK，彻底消除切后台后在途解锁反写密钥竞态。 */
    private fun setActiveSessionIfForeground(mode: VaultMode, newDek: ByteArray, expectedBgEpoch: Long) {
        synchronized(sessionLock) {
            if (disposed || !hostForeground || backgroundEpoch.get() != expectedBgEpoch) {
                Arrays.fill(newDek, 0.toByte())
                throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "App moved to background during unlock.")
            }
            activeDek?.let { Arrays.fill(it, 0.toByte()) }
            activeDek = newDek
            activeMode = mode
            sessionEpoch.incrementAndGet()
        }
        syncScreenSecureFlagOnMainThread()
    }

    internal fun currentSessionEpoch(): Long = sessionEpoch.get()

    internal fun isVaultUnlocked(): Boolean = synchronized(sessionLock) {
        activeDek != null && activeMode != VaultMode.NONE
    }

    /** 供火漆信封等本应用原生模块在暗室已解锁时获取短期 DEK 副本（调用方用毕须立即 Arrays.fill 清零）。 */
    internal fun copyUnlockedSessionOrNull(): Pair<ByteArray, VaultMode>? = synchronized(sessionLock) {
        val dek = activeDek ?: return null
        val mode = activeMode
        if (mode == VaultMode.NONE) return null
        dek.copyOf() to mode
    }

    /** 供火漆信封等本应用原生模块获取带会话代际的短期 DEK 副本，便于批量处理时逐项核验暗室未被锁定。 */
    internal fun copyUnlockedSessionWithEpochOrNull(): Triple<ByteArray, VaultMode, Long>? = synchronized(sessionLock) {
        val dek = activeDek ?: return null
        val mode = activeMode
        if (mode == VaultMode.NONE) return null
        Triple(dek.copyOf(), mode, sessionEpoch.get())
    }

    internal fun acquireTransientScreenSecure(token: String): Boolean {
        val clean = token.trim().ifEmpty { "default" }.take(96)
        synchronized(transientSecureLock) {
            val current = transientSecureTokens[clean] ?: 0
            if (current > 0 || transientSecureTokens.size < 64) {
                transientSecureTokens[clean] = (current + 1).coerceAtMost(64)
            }
        }
        val applied = shouldApplyScreenSecureFlag()
        syncScreenSecureFlagOnMainThread()
        return applied
    }

    internal fun releaseTransientScreenSecure(token: String): Boolean {
        val clean = token.trim().ifEmpty { "default" }.take(96)
        synchronized(transientSecureLock) {
            val current = transientSecureTokens[clean] ?: 0
            if (current <= 1) {
                transientSecureTokens.remove(clean)
            } else {
                transientSecureTokens[clean] = current - 1
            }
        }
        val applied = shouldApplyScreenSecureFlag()
        syncScreenSecureFlagOnMainThread()
        return applied
    }

    internal fun activeTransientScreenSecureCount(): Int = synchronized(transientSecureLock) {
        var total = 0
        for (count in transientSecureTokens.values) {
            if (count > 0) total += count
        }
        total
    }

    internal fun shouldApplyScreenSecureFlag(): Boolean =
        isScreenSecureEnabled() || isVaultUnlocked() || synchronized(transientSecureLock) { transientSecureTokens.isNotEmpty() }

    private fun syncScreenSecureFlagOnMainThread() {
        mainHandler.removeCallbacks(pendingScreenSecureSyncRunnable)
        applyScreenSecureFlagOnMainThread(shouldApplyScreenSecureFlag())
    }

    /**
     * 仅在用户主动拨动防截屏开关时延迟 190ms 同步 Window FLAG_SECURE：
     * 让 Flutter 滑块动画先 60/120fps 完整播完，避免 Android SurfaceFlinger 重配打断动画卡帧。
     */
    private fun scheduleScreenSecureSyncAfterAnimation() {
        mainHandler.removeCallbacks(pendingScreenSecureSyncRunnable)
        mainHandler.postDelayed(pendingScreenSecureSyncRunnable, 190L)
    }

    private fun clearInMemoryKeyAndLock() {
        synchronized(sessionLock) {
            activeDek?.let { Arrays.fill(it, 0.toByte()) }
            activeDek = null
            activeMode = VaultMode.NONE
            sessionEpoch.incrementAndGet()
        }
    }

    private fun copyActiveUnlockedSession(): Triple<ByteArray, VaultMode, Long> {
        synchronized(sessionLock) {
            val dek = activeDek
            val mode = activeMode
            if (dek == null || mode == VaultMode.NONE) {
                throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault is locked.")
            }
            return Triple(dek.copyOf(), mode, sessionEpoch.get())
        }
    }

    private fun copyActiveDekForMode(requiredMode: VaultMode): Pair<ByteArray, Long>? {
        synchronized(sessionLock) {
            val dek = activeDek ?: return null
            if (activeMode != requiredMode) return null
            return dek.copyOf() to sessionEpoch.get()
        }
    }

    private fun ensureSessionUnchanged(expectedEpoch: Long) {
        if (disposed || sessionEpoch.get() != expectedEpoch) {
            throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault session changed or locked.")
        }
    }

    private fun isScreenSecureEnabled(): Boolean = prefs.getBoolean(PREF_SCREEN_SECURE, false)

    private fun isCrossDeviceMigrationAllowed(): Boolean =
        !prefs.getBoolean(PREF_HEADER_BOUND, false) || prefs.getBoolean(PREF_MIGRATION_PENDING, false)

    private fun markHeaderBoundOnThisDevice() {
        prefs.edit()
            .putBoolean(PREF_HEADER_BOUND, true)
            .putBoolean(PREF_MIGRATION_PENDING, false)
            .apply()
    }

    private fun applyScreenSecureFlagOnMainThread(enabled: Boolean) {
        runOnMainThread {
            if (activity.isDestroyed) return@runOnMainThread
            if (lastAppliedScreenSecureFlag == enabled) return@runOnMainThread
            lastAppliedScreenSecureFlag = enabled
            if (enabled) {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            } else {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
        }
    }

    private fun stateFileForMode(mode: VaultMode): File =
        File(filesDir, "vault_state_${mode.wireValue}.enc")

    private fun mediaDirForMode(mode: VaultMode): File =
        File(File(filesDir, VAULT_MEDIA_DIR), mode.wireValue).apply { mkdirs() }

    private fun resolveVaultMediaFile(mode: VaultMode, vaultFileName: String): File {
        val dir = mediaDirForMode(mode)
        val candidate = File(dir, vaultFileName)
        val dirCanon = dir.canonicalPath
        val fileCanon = candidate.canonicalPath
        if (!fileCanon.startsWith("$dirCanon${File.separator}")) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Vault path escapes media directory.")
        }
        return candidate
    }

    private fun validateReadableSourceFile(sourcePath: String): File {
        val file = File(sourcePath)
        if (!file.isFile) {
            throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Source media file does not exist.")
        }
        // P0-3: 严格收紧至 user_photos/ 与 user_audio/ 单层合法文件，禁止任何跨分舱或状态文件访问。
        if (!VaultCryptoEngine.isAllowedEncryptSourceFile(file, filesDir)) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Source path must be a direct file inside user_photos or user_audio.",
            )
        }
        return file.canonicalFile
    }

    private fun readWyvmHeaderOnly(file: File): WyvmHeader {
        val headerBytes = ByteArray(VaultCryptoEngine.WYVM_HEADER_SIZE)
        FileInputStream(file).use { input ->
            var offset = 0
            while (offset < headerBytes.size) {
                val n = input.read(headerBytes, offset, headerBytes.size - offset)
                if (n <= 0) {
                    throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Truncated WYVM header.")
                }
                offset += n
            }
        }
        return try {
            VaultCryptoEngine.parseWyvmHeader(headerBytes)
        } catch (error: AEADBadTagException) {
            throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Invalid WYVM header.", cause = error)
        }
    }

    private fun readCurrentBootCount(): Int = VaultAndroidCompat.readBootCount(appContext)

    private fun syncMonotonicLockoutAnchor(header: VaultHeaderData, nowMs: Long) {
        val remaining = VaultCryptoEngine.remainingLockoutMs(header, nowMs)
        val editor = prefs.edit()
        if (remaining > 0L) {
            val bootCount = readCurrentBootCount()
            val monoDeadline = VaultAndroidCompat.elapsedRealtimeMs() + remaining
            editor.putString(PREF_LOCKOUT_MONO_DEADLINE_MS, monoDeadline.toString())
            editor.putString(PREF_LOCKOUT_BOOT_COUNT, bootCount.toString())
        } else {
            editor.putString(PREF_LOCKOUT_MONO_DEADLINE_MS, null)
            editor.putString(PREF_LOCKOUT_BOOT_COUNT, null)
        }
        VaultAndroidCompat.commitPrefs(editor)
    }

    private fun computeEffectiveRemainingLockoutMs(header: VaultHeaderData, nowMs: Long): Long {
        val savedMonoDeadline = prefs.getString(PREF_LOCKOUT_MONO_DEADLINE_MS, null)?.toLongOrNull() ?: 0L
        val savedBoot = prefs.getString(PREF_LOCKOUT_BOOT_COUNT, null)?.toIntOrNull() ?: -1
        val currentBoot = readCurrentBootCount()
        return VaultCryptoPrimitives.computeEffectiveRemainingLockoutMs(
            lockoutUntilMs = header.lockoutUntilMs,
            lastAttemptAtMs = header.lastAttemptAtMs,
            nowMs = nowMs,
            savedMonoDeadlineMs = savedMonoDeadline,
            nowMonoMs = VaultAndroidCompat.elapsedRealtimeMs(),
            savedBootCount = savedBoot,
            currentBootCount = currentBoot,
        )
    }

    private fun enforceMonotonicCooldownOrThrow(header: VaultHeaderData, nowMs: Long) {
        val effectiveRemaining = computeEffectiveRemainingLockoutMs(header, nowMs)
        if (effectiveRemaining > 0L) {
            throw VaultException(
                VaultCryptoEngine.ERR_VAULT_LOCKED_COOLDOWN,
                "Vault is in cooldown.",
                details = mapOf(
                    "failedAttempts" to header.failedAttempts,
                    "lockoutRemainingMs" to effectiveRemaining,
                ),
            )
        }
    }

    private fun readHeaderOrNull(): VaultHeaderData? = storageGate.withSharedAccess {
        if (!headerFile.isFile) return@withSharedAccess null
        val raw = headerFile.readText(StandardCharsets.UTF_8)
        VaultCryptoEngine.parseHeader(raw)
    }

    private fun writeHeaderAtomic(header: VaultHeaderData) {
        val bytes = VaultCryptoEngine.serializeHeader(header).toByteArray(StandardCharsets.UTF_8)
        writeBytesAtomic(headerFile, bytes)
    }

    private fun writeBytesAtomic(target: File, data: ByteArray) {
        val parent = target.parentFile
        if (parent != null && !parent.isDirectory && !parent.mkdirs()) {
            throw IOException("Failed to create parent directory")
        }
        val tmp = File(parent ?: filesDir, "${target.name}.tmp.${UUID.randomUUID()}")
        var committed = false
        try {
            FileOutputStream(tmp).use { fos ->
                fos.write(data)
                fos.flush()
                fos.fd.sync()
            }
            androidAtomicRename(tmp, target)
            committed = true
        } finally {
            if (!committed) {
                tmp.delete()
            }
        }
    }

    private fun androidAtomicRename(src: File, dst: File) {
        Os.rename(src.absolutePath, dst.absolutePath)
    }

    private fun ensureFreeSpace(requiredBytes: Long) {
        if (!filesDir.isDirectory) {
            filesDir.mkdirs()
        }
        val available = filesDir.usableSpace
        if (available < requiredBytes) {
            throw VaultException(ErrorClassifier.CODE_DISK_FULL, "Insufficient storage space for vault operation.")
        }
    }

    private fun executeOnVaultPool(
        onRejected: (Throwable) -> Unit,
        block: () -> Unit,
    ) {
        if (disposed) {
            onRejected(VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault controller disposed."))
            return
        }
        try {
            vaultExecutor.execute(block)
        } catch (error: Throwable) {
            onRejected(error)
        }
    }

    private fun submitVaultTask(
        result: MethodChannel.Result,
        action: String,
        block: () -> Any?,
    ) {
        val replied = AtomicBoolean(false)
        executeOnVaultPool(onRejected = { error -> replyErrorOnce(replied, result, action, error) }) {
            try {
                val value = block()
                replySuccessOnce(replied, result, value)
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, action, error)
            }
        }
    }

    private fun replySuccessOnce(replied: AtomicBoolean, result: MethodChannel.Result, value: Any?) {
        if (!replied.compareAndSet(false, true)) return
        runOnMainThread {
            result.success(value)
        }
    }

    private fun replyErrorOnce(
        replied: AtomicBoolean,
        result: MethodChannel.Result,
        action: String,
        error: Throwable,
    ) {
        val code = if (error is VaultException) {
            error.errorCode
        } else {
            ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
        }
        val details = (error as? VaultException)?.details
        ErrorClassifier.DiagnosticRing.record("vault", action, code)
        replyErrorCodeOnce(replied, result, code, error.message ?: code, details)
    }

    private fun replyErrorCodeOnce(
        replied: AtomicBoolean,
        result: MethodChannel.Result,
        code: String,
        message: String,
        details: Map<String, Any>?,
    ) {
        if (!replied.compareAndSet(false, true)) return
        runOnMainThread {
            result.error(code, message, details)
        }
    }

    private fun runOnMainThread(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
        } else {
            mainHandler.post(action)
        }
    }
}
