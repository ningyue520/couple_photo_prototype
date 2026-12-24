package com.withyou.couple_photo_prototype

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.view.HapticFeedbackConstants
import android.view.View
import java.util.EnumMap

/**
 * V10/V11 旗舰 X 轴线性马达触感词典纯逻辑规格与防黏连棘轮节流器（零 Android 依赖，支持 JVM 单测）。
 *
 * 完整覆盖全部 12 个触感 cue：
 * - 既有 5 项：`light_tap` / `glass_switch` / `magnetic_snap` / `sparkle_charge` / `polaroid_drop`
 * - V10 新增 7 项：`pre_detent_tension` / `detent_snap`（双脉冲 TICK+12ms+CLICK + 42ms 防黏连节流）
 *   / `boundary_thud` / `paper_flip` / `wax_crack` / `brass_stamp` / `crown_tick`
 */
object HapticCueCatalog {
    const val CUE_LIGHT_TAP = "light_tap"
    const val CUE_GLASS_SWITCH = "glass_switch"
    const val CUE_MAGNETIC_SNAP = "magnetic_snap"
    const val CUE_SPARKLE_CHARGE = "sparkle_charge"
    const val CUE_POLAROID_DROP = "polaroid_drop"

    const val CUE_PRE_DETENT_TENSION = "pre_detent_tension"
    const val CUE_DETENT_SNAP = "detent_snap"
    const val CUE_BOUNDARY_THUD = "boundary_thud"
    const val CUE_PAPER_FLIP = "paper_flip"
    const val CUE_WAX_CRACK = "wax_crack"
    const val CUE_BRASS_STAMP = "brass_stamp"
    const val CUE_CROWN_TICK = "crown_tick"

    /** 连跨多档防马达波形黏连棘轮节流阈值（ms）。 */
    const val DETENT_SNAP_THROTTLE_MS = 42L
    const val PRE_DETENT_THROTTLE_MS = 36L
    const val BOUNDARY_THUD_THROTTLE_MS = 65L
    const val CROWN_TICK_THROTTLE_MS = 24L

    enum class PrimitiveKind {
        CLICK,
        TICK,
        LOW_TICK,
        QUICK_RISE,
        SLOW_RISE,
        QUICK_FALL,
        THUD,
    }

    data class PrimitiveStep(
        val kind: PrimitiveKind,
        val scale: Float,
        val delayMs: Int = 0,
    )

    data class WaveformFallback(
        val timings: LongArray,
        val amplitudes: IntArray,
    )

    data class HapticCueSpec(
        val wireName: String,
        val primitives: List<PrimitiveStep>,
        val fallback: WaveformFallback,
        val minIntervalMs: Long = 0L,
        val legacyHeavyFeedback: Boolean = false,
    )

    private val SPECS: Map<String, HapticCueSpec> = linkedMapOf(
        // 既有 5 个基础触感（保留质感并升级 X 轴原语表达）
        CUE_LIGHT_TAP to HapticCueSpec(
            wireName = CUE_LIGHT_TAP,
            primitives = listOf(PrimitiveStep(PrimitiveKind.TICK, 0.42f, 0)),
            fallback = WaveformFallback(longArrayOf(0, 10), intArrayOf(0, 55)),
        ),
        CUE_GLASS_SWITCH to HapticCueSpec(
            wireName = CUE_GLASS_SWITCH,
            primitives = listOf(PrimitiveStep(PrimitiveKind.CLICK, 0.56f, 0)),
            fallback = WaveformFallback(longArrayOf(0, 12), intArrayOf(0, 85)),
        ),
        CUE_MAGNETIC_SNAP to HapticCueSpec(
            wireName = CUE_MAGNETIC_SNAP,
            primitives = listOf(
                PrimitiveStep(PrimitiveKind.TICK, 0.52f, 0),
                PrimitiveStep(PrimitiveKind.CLICK, 0.90f, 18),
            ),
            fallback = WaveformFallback(longArrayOf(0, 14, 28, 20), intArrayOf(0, 140, 0, 210)),
            legacyHeavyFeedback = true,
        ),
        CUE_SPARKLE_CHARGE to HapticCueSpec(
            wireName = CUE_SPARKLE_CHARGE,
            primitives = listOf(PrimitiveStep(PrimitiveKind.QUICK_RISE, 0.46f, 0)),
            fallback = WaveformFallback(longArrayOf(0, 12), intArrayOf(0, 55)),
        ),
        CUE_POLAROID_DROP to HapticCueSpec(
            wireName = CUE_POLAROID_DROP,
            primitives = listOf(
                PrimitiveStep(PrimitiveKind.TICK, 0.60f, 0),
                PrimitiveStep(PrimitiveKind.CLICK, 0.92f, 14),
            ),
            fallback = WaveformFallback(
                longArrayOf(0, 10, 16, 16),
                intArrayOf(0, 145, 0, 215),
            ),
            legacyHeavyFeedback = true,
        ),

        // V10 新增 7 个高定拟真触感词典
        CUE_PRE_DETENT_TENSION to HapticCueSpec(
            wireName = CUE_PRE_DETENT_TENSION,
            primitives = listOf(PrimitiveStep(PrimitiveKind.LOW_TICK, 0.36f, 0)),
            fallback = WaveformFallback(longArrayOf(0, 8), intArrayOf(0, 44)),
            minIntervalMs = PRE_DETENT_THROTTLE_MS,
        ),
        CUE_DETENT_SNAP to HapticCueSpec(
            wireName = CUE_DETENT_SNAP,
            primitives = listOf(
                PrimitiveStep(PrimitiveKind.TICK, 0.62f, 0),
                PrimitiveStep(PrimitiveKind.CLICK, 0.92f, 12),
            ),
            fallback = WaveformFallback(longArrayOf(0, 8, 12, 12), intArrayOf(0, 115, 0, 195)),
            minIntervalMs = DETENT_SNAP_THROTTLE_MS,
        ),
        CUE_BOUNDARY_THUD to HapticCueSpec(
            wireName = CUE_BOUNDARY_THUD,
            primitives = listOf(
                PrimitiveStep(PrimitiveKind.THUD, 0.80f, 0),
            ),
            fallback = WaveformFallback(longArrayOf(0, 24), intArrayOf(0, 130)),
            minIntervalMs = BOUNDARY_THUD_THROTTLE_MS,
            legacyHeavyFeedback = true,
        ),
        CUE_PAPER_FLIP to HapticCueSpec(
            wireName = CUE_PAPER_FLIP,
            primitives = listOf(
                PrimitiveStep(PrimitiveKind.LOW_TICK, 0.34f, 0),
                PrimitiveStep(PrimitiveKind.TICK, 0.52f, 18),
            ),
            fallback = WaveformFallback(longArrayOf(0, 9, 18, 11), intArrayOf(0, 58, 0, 96)),
        ),
        CUE_WAX_CRACK to HapticCueSpec(
            wireName = CUE_WAX_CRACK,
            primitives = listOf(
                PrimitiveStep(PrimitiveKind.TICK, 0.45f, 0),
                PrimitiveStep(PrimitiveKind.CLICK, 0.72f, 16),
                PrimitiveStep(PrimitiveKind.THUD, 0.88f, 22),
                PrimitiveStep(PrimitiveKind.QUICK_FALL, 0.56f, 14),
            ),
            fallback = WaveformFallback(
                longArrayOf(0, 10, 16, 14, 22, 22, 14, 12),
                intArrayOf(0, 80, 0, 150, 0, 200, 0, 95),
            ),
            legacyHeavyFeedback = true,
        ),
        CUE_BRASS_STAMP to HapticCueSpec(
            wireName = CUE_BRASS_STAMP,
            primitives = listOf(
                PrimitiveStep(PrimitiveKind.THUD, 0.94f, 0),
                PrimitiveStep(PrimitiveKind.CLICK, 0.68f, 10),
            ),
            fallback = WaveformFallback(longArrayOf(0, 24, 10, 12), intArrayOf(0, 205, 0, 135)),
            legacyHeavyFeedback = true,
        ),
        CUE_CROWN_TICK to HapticCueSpec(
            wireName = CUE_CROWN_TICK,
            primitives = listOf(PrimitiveStep(PrimitiveKind.TICK, 0.40f, 0)),
            fallback = WaveformFallback(longArrayOf(0, 6), intArrayOf(0, 52)),
            minIntervalMs = CROWN_TICK_THROTTLE_MS,
        ),
    )

    val ALL_CUE_NAMES: Set<String> = SPECS.keys

    // Separate cache key so a favorite tap never reuses the zoom effect.
    private val pinchSnap = HapticCueSpec(
        wireName = "pinch_snap",
        primitives = listOf(
            PrimitiveStep(PrimitiveKind.CLICK, 1.0f, 0),
            PrimitiveStep(PrimitiveKind.TICK, 0.55f, 8),
        ),
        fallback = WaveformFallback(longArrayOf(0, 14, 8, 7), intArrayOf(0, 255, 0, 130)),
        minIntervalMs = DETENT_SNAP_THROTTLE_MS,
        legacyHeavyFeedback = true,
    )

    fun specFor(rawCue: String?, pinch: Boolean = false): HapticCueSpec? {
        val key = rawCue?.trim()?.lowercase() ?: return null
        return if (pinch && key == CUE_DETENT_SNAP) pinchSnap else SPECS[key]
    }

    /**
     * V11 逐原语安全降级解析器（零 Android 依赖，支持 JVM 单测）：
     * 避免某些 Android 机型仅缺少单个高级原语（如 `PRIMITIVE_THUD` / `PRIMITIVE_LOW_TICK`）
     * 就将整条组合触感退化为极弱单脉冲“哑火”。
     */
    fun resolveSupportedPrimitives(
        requested: List<PrimitiveStep>,
        isKindSupported: (PrimitiveKind) -> Boolean,
    ): List<PrimitiveStep> {
        if (requested.isEmpty()) return emptyList()
        val resolved = ArrayList<PrimitiveStep>(requested.size)
        for (step in requested) {
            val fallbackChain: List<PrimitiveKind> = when (step.kind) {
                PrimitiveKind.THUD -> listOf(PrimitiveKind.THUD, PrimitiveKind.CLICK, PrimitiveKind.TICK)
                PrimitiveKind.LOW_TICK -> listOf(PrimitiveKind.LOW_TICK, PrimitiveKind.TICK, PrimitiveKind.CLICK)
                PrimitiveKind.QUICK_RISE -> listOf(PrimitiveKind.QUICK_RISE, PrimitiveKind.TICK, PrimitiveKind.CLICK)
                PrimitiveKind.SLOW_RISE -> listOf(PrimitiveKind.SLOW_RISE, PrimitiveKind.TICK, PrimitiveKind.CLICK)
                PrimitiveKind.QUICK_FALL -> listOf(PrimitiveKind.QUICK_FALL, PrimitiveKind.CLICK, PrimitiveKind.TICK)
                PrimitiveKind.CLICK -> listOf(PrimitiveKind.CLICK, PrimitiveKind.TICK)
                PrimitiveKind.TICK -> listOf(PrimitiveKind.TICK, PrimitiveKind.CLICK)
            }
            val matched = fallbackChain.firstOrNull { isKindSupported(it) } ?: return emptyList()
            resolved.add(step.copy(kind = matched))
        }
        return resolved
    }
}

/**
 * 线程安全的触感棘轮防黏连节流门控（支持测试注入自定义时钟）。
 */
class HapticThrottleGate {
    private val lastPlayedMsByCue = HashMap<String, Long>()

    @Synchronized
    fun shouldAllow(spec: HapticCueCatalog.HapticCueSpec, nowMs: Long): Boolean {
        val minGap = spec.minIntervalMs
        if (minGap <= 0L) {
            lastPlayedMsByCue[spec.wireName] = nowMs
            return true
        }
        val prev = lastPlayedMsByCue[spec.wireName]
        if (prev != null && nowMs >= prev && (nowMs - prev) < minGap) {
            return false
        }
        lastPlayedMsByCue[spec.wireName] = nowMs
        return true
    }

    @Synchronized
    fun reset() {
        lastPlayedMsByCue.clear()
    }
}

/**
 * Android 旗舰 X 轴线性马达组合引擎（全缓存零每帧 Binder IPC）：
 * - 优先执行纯内存棘轮节流，再读 1s 缓存系统设置；
 * - 首次探测后永久缓存 `Vibrator`、`hasVibrator`、`hasAmplitudeControl`、权限位、7 种硬件原语能力位图与已拼装的 `VibrationEffect`，
 *   彻底根治 120Hz 手势期间逐原语重复发起最多 12 次跨进程 `areAllPrimitivesSupported` Binder IPC 的卡顿。
 */
class HapticCompositionEngine(
    private val context: Context,
) {
    private val appContext = context.applicationContext
    private val throttleGate = HapticThrottleGate()
    private val cacheLock = Any()
    private val cachedEffects = HashMap<String, VibrationEffect>()
    @Volatile
    private var cachedPrimitiveSupport: Map<HapticCueCatalog.PrimitiveKind, Boolean>? = null
    @Volatile
    private var cachedVibratorResolved = false
    @Volatile
    private var cachedVibrator: Vibrator? = null
    @Volatile
    private var cachedHasVibrator: Boolean = false
    @Volatile
    private var cachedHasAmplitudeControl: Boolean = false
    @Volatile
    private var cachedHasPermission: Boolean? = null
    @Volatile
    private var lastSettingCheckMonoMs: Long = -1L
    @Volatile
    private var lastSystemHapticsEnabled: Boolean = true
    private val cachedTouchAttrs: VibrationAttributes? by lazy {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            try {
                VibrationAttributes.Builder()
                    .setUsage(VibrationAttributes.USAGE_TOUCH)
                    .build()
            } catch (_: Throwable) {
                null
            }
        } else {
            null
        }
    }

    private fun isSystemHapticFeedbackEnabled(nowMs: Long): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return true
        val prevCheck = lastSettingCheckMonoMs
        if (prevCheck >= 0L && nowMs >= prevCheck && (nowMs - prevCheck) < 1_000L) {
            return lastSystemHapticsEnabled
        }
        val enabled = try {
            @Suppress("DEPRECATION")
            Settings.System.getInt(
                appContext.contentResolver,
                Settings.System.HAPTIC_FEEDBACK_ENABLED,
                1,
            ) != 0
        } catch (_: Throwable) {
            true
        }
        lastSystemHapticsEnabled = enabled
        lastSettingCheckMonoMs = nowMs
        return enabled
    }

    private fun ensureVibratorCached(): Vibrator? {
        if (cachedVibratorResolved) return cachedVibrator
        synchronized(cacheLock) {
            if (cachedVibratorResolved) return cachedVibrator
            val resolved = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    (appContext.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
                } else {
                    @Suppress("DEPRECATION")
                    appContext.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                }
            } catch (_: Throwable) {
                null
            }
            cachedVibrator = resolved
            cachedHasVibrator = try {
                resolved?.hasVibrator() == true
            } catch (_: Throwable) {
                false
            }
            cachedHasAmplitudeControl = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    resolved?.hasAmplitudeControl() == true
                } else {
                    false
                }
            } catch (_: Throwable) {
                false
            }
            cachedVibratorResolved = true
            return resolved
        }
    }

    private fun hasVibratePermissionCached(): Boolean {
        cachedHasPermission?.let { return it }
        val granted = try {
            appContext.checkSelfPermission(Manifest.permission.VIBRATE) == PackageManager.PERMISSION_GRANTED
        } catch (_: Throwable) {
            false
        }
        cachedHasPermission = granted
        return granted
    }

    private fun ensurePrimitiveSupportMap(vibrator: Vibrator): Map<HapticCueCatalog.PrimitiveKind, Boolean> {
        cachedPrimitiveSupport?.let { return it }
        synchronized(cacheLock) {
            cachedPrimitiveSupport?.let { return it }
            val map = EnumMap<HapticCueCatalog.PrimitiveKind, Boolean>(HapticCueCatalog.PrimitiveKind::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                for (kind in HapticCueCatalog.PrimitiveKind.values()) {
                    val pid = mapPrimitiveId(kind)
                    map[kind] = if (pid == 0) {
                        false
                    } else {
                        try {
                            vibrator.areAllPrimitivesSupported(pid)
                        } catch (_: Throwable) {
                            false
                        }
                    }
                }
            } else {
                for (kind in HapticCueCatalog.PrimitiveKind.values()) {
                    map[kind] = false
                }
            }
            cachedPrimitiveSupport = map
            return map
        }
    }

    fun play(rawCue: String?, fallbackView: View? = null, pinch: Boolean = false): Boolean {
        val spec = HapticCueCatalog.specFor(rawCue, pinch) ?: return false
        val nowMs = SystemClock.elapsedRealtime()
        // 优先走零成本内存棘轮节流，彻底避免 120Hz 手势被节流的帧仍在主线程打 Binder IPC
        if (!throttleGate.shouldAllow(spec, nowMs)) {
            return false
        }
        if (!isSystemHapticFeedbackEnabled(nowMs)) {
            return false
        }

        val vibrator = ensureVibratorCached()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            vibrator != null &&
            cachedHasVibrator &&
            hasVibratePermissionCached()
        ) {
            try {
                val effect = getOrBuildEffect(vibrator, spec)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    val attrs = cachedTouchAttrs
                    if (attrs != null) {
                        vibrator.vibrate(effect, attrs)
                    } else {
                        @Suppress("DEPRECATION")
                        vibrator.vibrate(effect)
                    }
                } else {
                    @Suppress("DEPRECATION")
                    vibrator.vibrate(effect)
                }
                return true
            } catch (_: Throwable) {
                // 硬件/ROM 异常静默降级至 View 触感，绝不阻断交互
            }
        }

        if (fallbackView != null) {
            val constant = when {
                spec.legacyHeavyFeedback -> HapticFeedbackConstants.LONG_PRESS
                spec.wireName == HapticCueCatalog.CUE_CROWN_TICK ||
                    spec.wireName == HapticCueCatalog.CUE_DETENT_SNAP ->
                    HapticFeedbackConstants.CLOCK_TICK
                else -> HapticFeedbackConstants.KEYBOARD_TAP
            }
            return try {
                fallbackView.performHapticFeedback(constant)
                true
            } catch (_: Throwable) {
                false
            }
        }
        return false
    }

    private fun getOrBuildEffect(
        vibrator: Vibrator,
        spec: HapticCueCatalog.HapticCueSpec,
    ): VibrationEffect {
        synchronized(cacheLock) {
            cachedEffects[spec.wireName]?.let { return it }
        }
        val built = buildBestEffect(vibrator, spec)
        synchronized(cacheLock) {
            cachedEffects[spec.wireName] = built
        }
        return built
    }

    private fun buildBestEffect(
        vibrator: Vibrator,
        spec: HapticCueCatalog.HapticCueSpec,
    ): VibrationEffect {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && spec.primitives.isNotEmpty()) {
            val supportMap = ensurePrimitiveSupportMap(vibrator)
            val resolvedSteps = HapticCueCatalog.resolveSupportedPrimitives(spec.primitives) { kind ->
                supportMap[kind] == true
            }
            if (resolvedSteps.isNotEmpty()) {
                val comp = VibrationEffect.startComposition()
                for (step in resolvedSteps) {
                    val scale = step.scale.coerceIn(0.05f, 1.0f)
                    val delay = step.delayMs.coerceAtLeast(0)
                    comp.addPrimitive(mapPrimitiveId(step.kind), scale, delay)
                }
                return comp.compose()
            }
        }

        val fb = spec.fallback
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (fb.timings.size == 2 && fb.timings[0] == 0L) {
                val amp = if (cachedHasAmplitudeControl) {
                    fb.amplitudes[1].coerceIn(1, 255)
                } else {
                    VibrationEffect.DEFAULT_AMPLITUDE
                }
                return VibrationEffect.createOneShot(fb.timings[1].coerceAtLeast(1L), amp)
            }
            return if (cachedHasAmplitudeControl) {
                VibrationEffect.createWaveform(fb.timings, fb.amplitudes, -1)
            } else {
                VibrationEffect.createWaveform(fb.timings, -1)
            }
        }
        return VibrationEffect.createOneShot(10L, VibrationEffect.DEFAULT_AMPLITUDE)
    }

    private fun mapPrimitiveId(kind: HapticCueCatalog.PrimitiveKind): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return 0
        }
        return when (kind) {
            HapticCueCatalog.PrimitiveKind.CLICK -> VibrationEffect.Composition.PRIMITIVE_CLICK
            HapticCueCatalog.PrimitiveKind.TICK -> VibrationEffect.Composition.PRIMITIVE_TICK
            HapticCueCatalog.PrimitiveKind.QUICK_RISE -> VibrationEffect.Composition.PRIMITIVE_QUICK_RISE
            HapticCueCatalog.PrimitiveKind.SLOW_RISE -> VibrationEffect.Composition.PRIMITIVE_SLOW_RISE
            HapticCueCatalog.PrimitiveKind.QUICK_FALL -> VibrationEffect.Composition.PRIMITIVE_QUICK_FALL
            HapticCueCatalog.PrimitiveKind.LOW_TICK ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    VibrationEffect.Composition.PRIMITIVE_LOW_TICK
                } else {
                    VibrationEffect.Composition.PRIMITIVE_TICK
                }
            HapticCueCatalog.PrimitiveKind.THUD ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    VibrationEffect.Composition.PRIMITIVE_THUD
                } else {
                    VibrationEffect.Composition.PRIMITIVE_CLICK
                }
        }
    }
}
