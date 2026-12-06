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

/**
 * V10.0 旗舰 X 轴线性马达触感词典纯逻辑规格与防黏连棘轮节流器（零 Android 依赖，支持 JVM 单测）。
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
                PrimitiveStep(PrimitiveKind.THUD, 0.72f, 0),
                PrimitiveStep(PrimitiveKind.LOW_TICK, 0.40f, 16),
            ),
            fallback = WaveformFallback(longArrayOf(0, 22), intArrayOf(0, 110)),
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

    fun specFor(rawCue: String?): HapticCueSpec? {
        val key = rawCue?.trim()?.lowercase() ?: return null
        return SPECS[key]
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
 * Android 旗舰 X 轴线性马达组合引擎：
 * - Android 11+ (API 30+) 优先使用 `VibrationEffect.Composition` 原语精确拼装（含 API 31+ `PRIMITIVE_THUD` / `PRIMITIVE_LOW_TICK` 动态能力探测与安全映射）；
 * - 旧版 Android 8–10 或不支持硬件原语的马达自动优雅降级为精细振幅 `VibrationEffect.createWaveform`；
 * - 无权限/无马达时安全回退至 `View.performHapticFeedback`，绝不抛异常阻断手势。
 */
class HapticCompositionEngine(
    private val context: Context,
) {
    private val appContext = context.applicationContext
    private val throttleGate = HapticThrottleGate()

    fun play(rawCue: String?, fallbackView: View? = null): Boolean {
        val spec = HapticCueCatalog.specFor(rawCue) ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            @Suppress("DEPRECATION")
            if (Settings.System.getInt(
                    appContext.contentResolver,
                    Settings.System.HAPTIC_FEEDBACK_ENABLED,
                    1,
                ) == 0
            ) {
                return false
            }
        }
        val nowMs = SystemClock.elapsedRealtime()
        if (!throttleGate.shouldAllow(spec, nowMs)) {
            return false
        }

        val vibrator = resolveVibrator()
        val hasPermission = appContext.checkSelfPermission(Manifest.permission.VIBRATE) ==
            PackageManager.PERMISSION_GRANTED
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            vibrator?.hasVibrator() == true &&
            hasPermission
        ) {
            try {
                val effect = buildBestEffect(vibrator, spec)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    val attrs = VibrationAttributes.Builder()
                        .setUsage(VibrationAttributes.USAGE_TOUCH)
                        .build()
                    vibrator.vibrate(effect, attrs)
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
            fallbackView.performHapticFeedback(constant)
            return true
        }
        return false
    }

    private fun resolveVibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (appContext.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            appContext.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    private fun buildBestEffect(
        vibrator: Vibrator,
        spec: HapticCueCatalog.HapticCueSpec,
    ): VibrationEffect {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && spec.primitives.isNotEmpty()) {
            val mappedIds = spec.primitives.map { mapPrimitiveId(it.kind) }.toIntArray()
            val supported = try {
                vibrator.areAllPrimitivesSupported(*mappedIds)
            } catch (_: Throwable) {
                false
            }
            if (supported) {
                val comp = VibrationEffect.startComposition()
                for (i in spec.primitives.indices) {
                    val step = spec.primitives[i]
                    val scale = step.scale.coerceIn(0.05f, 1.0f)
                    val delay = step.delayMs.coerceAtLeast(0)
                    comp.addPrimitive(mappedIds[i], scale, delay)
                }
                return comp.compose()
            }
        }

        val fb = spec.fallback
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (fb.timings.size == 2 && fb.timings[0] == 0L) {
                val amp = if (vibrator.hasAmplitudeControl()) {
                    fb.amplitudes[1].coerceIn(1, 255)
                } else {
                    VibrationEffect.DEFAULT_AMPLITUDE
                }
                return VibrationEffect.createOneShot(fb.timings[1].coerceAtLeast(1L), amp)
            }
            return if (vibrator.hasAmplitudeControl()) {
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
