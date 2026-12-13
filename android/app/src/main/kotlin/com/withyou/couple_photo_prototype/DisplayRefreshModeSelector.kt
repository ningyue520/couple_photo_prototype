package com.withyou.couple_photo_prototype

/**
 * V12.0 M2 (`P-08`) 显示刷新率偏好模式：
 * - [HIGH]: 日常交互、看图、时间线保持设备支持的最高刷新率（如 120Hz / 144Hz）；
 * - [AMBIENT_LOW_POWER]: 平板全屏电子时钟静态床头摆件无交互态切入低刷省电（优先 30Hz–60Hz）。
 */
enum class RefreshPreferenceMode(val wireName: String) {
    HIGH("high"),
    AMBIENT_LOW_POWER("ambient_low_power");

    companion object {
        fun fromWire(raw: String?): RefreshPreferenceMode = when (raw?.trim()?.lowercase()) {
            "ambient_low_power", "ambient", "low", "low_power" -> AMBIENT_LOW_POWER
            else -> HIGH
        }
    }
}

data class RefreshModeCandidate(
    val modeId: Int,
    val physicalWidth: Int,
    val physicalHeight: Int,
    val refreshRate: Float,
)

object DisplayRefreshModeSelector {
    fun selectPreferredMode(
        candidates: List<RefreshModeCandidate>,
        currentWidth: Int,
        currentHeight: Int,
        preference: RefreshPreferenceMode,
    ): RefreshModeCandidate? {
        val sameResolution = candidates.filter {
            it.physicalWidth == currentWidth &&
                it.physicalHeight == currentHeight &&
                it.refreshRate.isFinite() &&
                it.refreshRate > 0f
        }
        if (sameResolution.isEmpty()) return null
        return when (preference) {
            RefreshPreferenceMode.HIGH -> sameResolution.maxByOrNull { it.refreshRate }
            RefreshPreferenceMode.AMBIENT_LOW_POWER -> {
                val lowPowerPool = sameResolution.filter { it.refreshRate in 29.5f..60.5f }
                if (lowPowerPool.isNotEmpty()) {
                    lowPowerPool.minByOrNull { it.refreshRate }
                } else {
                    sameResolution.minByOrNull { it.refreshRate }
                }
            }
        }
    }
}
