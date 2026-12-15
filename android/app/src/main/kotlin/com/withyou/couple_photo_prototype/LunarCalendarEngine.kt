package com.withyou.couple_photo_prototype

import java.util.Calendar
import java.util.TimeZone

/**
 * 1900–2100 年离线纯 Kotlin 公农历互转与闰月算法引擎（零 Android 依赖，支持 JVM 独立单测）。
 *
 * 与 Dart 端 `lib/utils/lunar_calendar.dart` 100% 保持位图数据、基准日（1900-01-31 = 农历 1900 正月初一）
 * 及平年闰月回落正同月、小月三十钳制廿九规则完全一致。
 */
object LunarCalendarEngine {
    const val MIN_YEAR = 1900
    const val MAX_YEAR = 2100

    private const val MILLIS_PER_DAY = 86_400_000L

    // 1900-01-31 00:00:00 UTC 距离 Unix 纪元的天数（负数）
    private val BASE_EPOCH_DAY: Long = solarToEpochDay(1900, 1, 31)

    /** 1900–2100 年共 201 年标准农历位图数据（与 Dart 端 `LunarCalendar.lunarInfo` 逐项一致）。 */
    val LUNAR_INFO: IntArray = intArrayOf(
        0x04bd8, 0x04ae0, 0x0a570, 0x054d5, 0x0d260, 0x0d950, 0x16554, 0x056a0, 0x09ad0, 0x055d2, // 1900-1909
        0x04ae0, 0x0a5b6, 0x0a4d0, 0x0d250, 0x1d255, 0x0b540, 0x0d6a0, 0x0ada2, 0x095b0, 0x14977, // 1910-1919
        0x04970, 0x0a4b0, 0x0b4b5, 0x06a50, 0x06d40, 0x1ab54, 0x02b60, 0x09570, 0x052f2, 0x04970, // 1920-1929
        0x06566, 0x0d4a0, 0x0ea50, 0x06e95, 0x05ad0, 0x02b60, 0x186e3, 0x092e0, 0x1c8d7, 0x0c950, // 1930-1939
        0x0d4a0, 0x1d8a6, 0x0b550, 0x056a0, 0x1a5b4, 0x025d0, 0x092d0, 0x0d2b2, 0x0a950, 0x0b557, // 1940-1949
        0x06ca0, 0x0b550, 0x15355, 0x04da0, 0x0a5b0, 0x14573, 0x052b0, 0x0a9a8, 0x0e950, 0x06aa0, // 1950-1959
        0x0aea6, 0x0ab50, 0x04b60, 0x0aae4, 0x0a570, 0x05260, 0x0f263, 0x0d950, 0x05b57, 0x056a0, // 1960-1969
        0x096d0, 0x04dd5, 0x04ad0, 0x0a4d0, 0x0d4d4, 0x0d250, 0x0d558, 0x0b540, 0x0b6a0, 0x195a6, // 1970-1979
        0x095b0, 0x049b0, 0x0a974, 0x0a4b0, 0x0b27a, 0x06a50, 0x06d40, 0x0af46, 0x0ab60, 0x09570, // 1980-1989
        0x04af5, 0x04970, 0x064b0, 0x074a3, 0x0ea50, 0x06b58, 0x055c0, 0x0ab60, 0x096d5, 0x092e0, // 1990-1999
        0x0c960, 0x0d954, 0x0d4a0, 0x0da50, 0x07552, 0x056a0, 0x0abb7, 0x025d0, 0x092d0, 0x0cab5, // 2000-2009
        0x0a950, 0x0b4a0, 0x0baa4, 0x0ad50, 0x055d9, 0x04ba0, 0x0a5b0, 0x15176, 0x052b0, 0x0a930, // 2010-2019
        0x07954, 0x06aa0, 0x0ad50, 0x05b52, 0x04b60, 0x0a6e6, 0x0a4e0, 0x0d260, 0x0ea65, 0x0d530, // 2020-2029
        0x05aa0, 0x076a3, 0x096d0, 0x04afb, 0x04ad0, 0x0a4d0, 0x1d0b6, 0x0d250, 0x0d520, 0x0dd45, // 2030-2039
        0x0b5a0, 0x056d0, 0x055b2, 0x049b0, 0x0a577, 0x0a4b0, 0x0aa50, 0x1b255, 0x06d20, 0x0ada0, // 2040-2049
        0x14b63, 0x09370, 0x049f8, 0x04970, 0x064b0, 0x168a6, 0x0ea50, 0x06b20, 0x1a6c4, 0x0aae0, // 2050-2059
        0x0a2e0, 0x0d2e3, 0x0c960, 0x0d557, 0x0d4a0, 0x0da50, 0x05d55, 0x056a0, 0x0a6d0, 0x055d4, // 2060-2069
        0x052d0, 0x0a9b8, 0x0a950, 0x0b4a0, 0x0b6a6, 0x0ad50, 0x055a0, 0x0aba4, 0x0a5b0, 0x052b0, // 2070-2079
        0x0b273, 0x06930, 0x07337, 0x06aa0, 0x0ad50, 0x14b55, 0x04b60, 0x0a570, 0x054e4, 0x0d160, // 2080-2089
        0x0e968, 0x0d520, 0x0daa0, 0x16aa6, 0x056d0, 0x04ae0, 0x0a9d4, 0x0a2d0, 0x0d150, 0x0f252, // 2090-2099
        0x0d520, // 2100
    )

    private val MONTH_NAMES = arrayOf(
        "", "正月", "二月", "三月", "四月", "五月", "六月",
        "七月", "八月", "九月", "十月", "冬月", "腊月",
    )
    private val DAY_PREFIXES = arrayOf("初", "十", "廿", "三")
    private val DAY_DIGITS = arrayOf("十", "一", "二", "三", "四", "五", "六", "七", "八", "九")

    data class SolarDate(
        val year: Int,
        val month: Int,
        val day: Int,
    ) : Comparable<SolarDate> {
        fun toStorageString(): String =
            "${year.toString().padStart(4, '0')}.${month.toString().padStart(2, '0')}.${day.toString().padStart(2, '0')}"

        fun toEpochDay(): Long = solarToEpochDay(year, month, day)

        override fun compareTo(other: SolarDate): Int =
            compareValuesBy(this, other, { it.year }, { it.month }, { it.day })
    }

    data class LunarDate(
        val year: Int,
        val month: Int,
        val day: Int,
        val isLeapMonth: Boolean = false,
    ) {
        fun toStorageString(): String =
            "${year.toString().padStart(4, '0')}.${month.toString().padStart(2, '0')}.${day.toString().padStart(2, '0')}"
    }

    data class ResolvedLunarOccurrence(
        val solarDate: SolarDate,
        val actualLunarDate: LunarDate,
        val isLeapMonthFallback: Boolean = false,
        val isDayClamped: Boolean = false,
    )

    data class NextOccurrenceResult(
        val targetSolar: SolarDate,
        val daysUntil: Int,
        val isLeapMonthFallback: Boolean = false,
        val isDayClamped: Boolean = false,
    )

    fun leapMonthOfYear(lunarYear: Int): Int {
        if (lunarYear !in MIN_YEAR..MAX_YEAR) return 0
        return LUNAR_INFO[lunarYear - MIN_YEAR] and 0xF
    }

    fun leapMonthDays(lunarYear: Int): Int {
        if (leapMonthOfYear(lunarYear) == 0) return 0
        return if ((LUNAR_INFO[lunarYear - MIN_YEAR] and 0x10000) != 0) 30 else 29
    }

    fun monthDays(lunarYear: Int, lunarMonth: Int): Int {
        if (lunarYear !in MIN_YEAR..MAX_YEAR || lunarMonth !in 1..12) return 0
        return if ((LUNAR_INFO[lunarYear - MIN_YEAR] and (0x10000 shr lunarMonth)) != 0) 30 else 29
    }

    fun yearDays(lunarYear: Int): Int {
        if (lunarYear !in MIN_YEAR..MAX_YEAR) return 0
        val info = LUNAR_INFO[lunarYear - MIN_YEAR]
        var sum = 348
        var mask = 0x8000
        while (mask > 0x8) {
            if ((info and mask) != 0) sum++
            mask = mask shr 1
        }
        return sum + leapMonthDays(lunarYear)
    }

    fun isValidLunarDate(
        year: Int,
        month: Int,
        day: Int,
        isLeapMonth: Boolean = false,
    ): Boolean {
        if (year !in MIN_YEAR..MAX_YEAR || month !in 1..12 || day < 1) return false
        return if (isLeapMonth) {
            leapMonthOfYear(year) == month && day <= leapMonthDays(year)
        } else {
            day <= monthDays(year, month)
        }
    }

    fun solarToLunar(year: Int, month: Int, day: Int): LunarDate? {
        if (!isValidSolarDate(year, month, day)) return null
        var offset = (solarToEpochDay(year, month, day) - BASE_EPOCH_DAY).toInt()
        if (offset < 0) return null

        var lunarYear = MIN_YEAR
        while (lunarYear <= MAX_YEAR) {
            val daysInYear = yearDays(lunarYear)
            if (offset < daysInYear) break
            offset -= daysInYear
            lunarYear++
        }
        if (lunarYear > MAX_YEAR) return null

        val leap = leapMonthOfYear(lunarYear)
        for (m in 1..12) {
            val regularDays = monthDays(lunarYear, m)
            if (offset < regularDays) {
                return LunarDate(
                    year = lunarYear,
                    month = m,
                    day = offset + 1,
                    isLeapMonth = false,
                )
            }
            offset -= regularDays
            if (leap == m) {
                val leapDays = leapMonthDays(lunarYear)
                if (offset < leapDays) {
                    return LunarDate(
                        year = lunarYear,
                        month = m,
                        day = offset + 1,
                        isLeapMonth = true,
                    )
                }
                offset -= leapDays
            }
        }
        return null
    }

    fun lunarToSolar(
        lunarYear: Int,
        lunarMonth: Int,
        lunarDay: Int,
        isLeapMonth: Boolean = false,
    ): SolarDate? {
        if (!isValidLunarDate(lunarYear, lunarMonth, lunarDay, isLeapMonth)) return null
        var offset = 0L
        for (y in MIN_YEAR until lunarYear) {
            offset += yearDays(y)
        }
        val leap = leapMonthOfYear(lunarYear)
        for (m in 1 until lunarMonth) {
            offset += monthDays(lunarYear, m)
            if (leap == m) {
                offset += leapMonthDays(lunarYear)
            }
        }
        if (isLeapMonth && leap == lunarMonth) {
            offset += monthDays(lunarYear, lunarMonth)
        }
        offset += (lunarDay - 1).toLong()
        return epochDayToSolar(BASE_EPOCH_DAY + offset)
    }

    fun resolveOccurrenceInLunarYear(
        lunarYear: Int,
        targetMonth: Int,
        targetDay: Int,
        targetIsLeapMonth: Boolean = false,
    ): ResolvedLunarOccurrence? {
        if (lunarYear !in MIN_YEAR..MAX_YEAR || targetMonth !in 1..12 || targetDay !in 1..30) return null
        val leap = leapMonthOfYear(lunarYear)
        val actualIsLeap = targetIsLeapMonth && leap == targetMonth
        val isLeapFallback = targetIsLeapMonth && !actualIsLeap
        val maxDays = if (actualIsLeap) leapMonthDays(lunarYear) else monthDays(lunarYear, targetMonth)
        if (maxDays <= 0) return null
        val clampedDay = targetDay.coerceIn(1, maxDays)
        val isDayClamped = clampedDay != targetDay
        val solar = lunarToSolar(lunarYear, targetMonth, clampedDay, actualIsLeap) ?: return null
        return ResolvedLunarOccurrence(
            solarDate = solar,
            actualLunarDate = LunarDate(lunarYear, targetMonth, clampedDay, actualIsLeap),
            isLeapMonthFallback = isLeapFallback,
            isDayClamped = isDayClamped,
        )
    }

    /**
     * 计算公历或农历纪念日相对于 [today] 的下一次（或当天/单次）发生日与剩余天数。
     */
    fun resolveNextAnniversary(
        rawDate: String,
        calendarType: String,
        isLeapMonth: Boolean,
        repeatYearly: Boolean,
        today: SolarDate,
    ): NextOccurrenceResult? {
        val parts = rawDate.trim().split('.', '-', '/')
        if (parts.size != 3) return null
        val y = parts[0].toIntOrNull() ?: return null
        val m = parts[1].toIntOrNull() ?: return null
        val d = parts[2].toIntOrNull() ?: return null

        val isLunar = calendarType.trim().equals("lunar", ignoreCase = true)
        val todayEpoch = today.toEpochDay()

        if (!isLunar) {
            if (!isValidSolarDate(y, m, d)) return null
            if (!repeatYearly) {
                val target = SolarDate(y, m, d)
                return NextOccurrenceResult(
                    targetSolar = target,
                    daysUntil = (target.toEpochDay() - todayEpoch).toInt(),
                )
            }
            val thisYearDay = d.coerceAtMost(solarMonthDays(today.year, m))
            val thisYearTarget = SolarDate(today.year, m, thisYearDay)
            val target = if (thisYearTarget >= today) {
                thisYearTarget
            } else {
                val nextYear = today.year + 1
                SolarDate(nextYear, m, d.coerceAtMost(solarMonthDays(nextYear, m)))
            }
            return NextOccurrenceResult(
                targetSolar = target,
                daysUntil = (target.toEpochDay() - todayEpoch).toInt(),
            )
        }

        // 农历模式
        if (!repeatYearly) {
            val resolved = resolveOccurrenceInLunarYear(
                lunarYear = y,
                targetMonth = m,
                targetDay = d,
                targetIsLeapMonth = isLeapMonth,
            ) ?: return null
            return NextOccurrenceResult(
                targetSolar = resolved.solarDate,
                daysUntil = (resolved.solarDate.toEpochDay() - todayEpoch).toInt(),
                isLeapMonthFallback = resolved.isLeapMonthFallback,
                isDayClamped = resolved.isDayClamped,
            )
        }

        val todayLunar = solarToLunar(today.year, today.month, today.day) ?: return null
        val startLunarYear = (todayLunar.year - 1).coerceAtLeast(MIN_YEAR)
        val endLunarYear = (todayLunar.year + 2).coerceAtMost(MAX_YEAR)
        for (candidateYear in startLunarYear..endLunarYear) {
            val resolved = resolveOccurrenceInLunarYear(
                lunarYear = candidateYear,
                targetMonth = m,
                targetDay = d,
                targetIsLeapMonth = isLeapMonth,
            ) ?: continue
            if (resolved.solarDate >= today) {
                return NextOccurrenceResult(
                    targetSolar = resolved.solarDate,
                    daysUntil = (resolved.solarDate.toEpochDay() - todayEpoch).toInt(),
                    isLeapMonthFallback = resolved.isLeapMonthFallback,
                    isDayClamped = resolved.isDayClamped,
                )
            }
        }
        return null
    }

    fun resolveTraditionalFestival(
        date: LunarDate,
        lunarYear: Int,
        traditional: Boolean = false,
    ): String? {
        if (date.isLeapMonth || date.year != lunarYear ||
            !isValidLunarDate(lunarYear, date.month, date.day)
        ) return null
        if (date.month == 12 && date.day == monthDays(lunarYear, 12)) return "除夕"
        return when (date.month to date.day) {
            1 to 1 -> if (traditional) "春節" else "春节"
            1 to 15 -> "元宵"
            5 to 5 -> "端午"
            7 to 7 -> "七夕"
            8 to 15 -> "中秋"
            9 to 9 -> if (traditional) "重陽" else "重阳"
            12 to 8 -> if (traditional) "臘八" else "腊八"
            else -> null
        }
    }

    fun formatMonthOnly(month: Int, isLeapMonth: Boolean = false, traditional: Boolean = false): String {
        if (month !in 1..12) return ""
        val name = if (traditional && month == 12) "臘月" else MONTH_NAMES[month]
        if (traditional && isLeapMonth) return "閏$name"
        return if (isLeapMonth) "闰$name" else name
    }

    fun formatDayOnly(day: Int): String {
        if (day !in 1..30) return ""
        return when (day) {
            10 -> "初十"
            20 -> "二十"
            30 -> "三十"
            else -> "${DAY_PREFIXES[day / 10]}${DAY_DIGITS[day % 10]}"
        }
    }

    fun formatMonthDay(
        month: Int,
        day: Int,
        isLeapMonth: Boolean = false,
        withPrefix: Boolean = true,
        traditional: Boolean = false,
    ): String {
        val m = formatMonthOnly(month, isLeapMonth, traditional)
        val d = formatDayOnly(day)
        if (m.isEmpty() || d.isEmpty()) return ""
        if (isLeapMonth) return "$m$d"
        return if (withPrefix) (if (traditional) "農曆" else "农历") + "$m$d" else "$m$d"
    }

    fun formatLunarDate(
        date: LunarDate,
        includeYear: Boolean = false,
        withPrefix: Boolean = true,
        traditional: Boolean = false,
    ): String {
        val m = formatMonthOnly(date.month, date.isLeapMonth, traditional)
        val d = formatDayOnly(date.day)
        if (m.isEmpty() || d.isEmpty()) return ""
        if (includeYear) {
            return if (withPrefix) (if (traditional) "農曆" else "农历") + "${date.year}年$m$d" else "${date.year}年$m$d"
        }
        return formatMonthDay(date.month, date.day, date.isLeapMonth, withPrefix, traditional)
    }

    fun todayLocalSolarDate(): SolarDate {
        val cal = Calendar.getInstance()
        return SolarDate(
            year = cal.get(Calendar.YEAR),
            month = cal.get(Calendar.MONTH) + 1,
            day = cal.get(Calendar.DAY_OF_MONTH),
        )
    }

    fun isLeapSolarYear(year: Int): Boolean =
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)

    fun solarMonthDays(year: Int, month: Int): Int = when (month) {
        1, 3, 5, 7, 8, 10, 12 -> 31
        4, 6, 9, 11 -> 30
        2 -> if (isLeapSolarYear(year)) 29 else 28
        else -> 0
    }

    fun isValidSolarDate(year: Int, month: Int, day: Int): Boolean =
        year in 1900..2101 && month in 1..12 && day in 1..solarMonthDays(year, month)

    fun solarToEpochDay(year: Int, month: Int, day: Int): Long {
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
            clear()
            set(Calendar.YEAR, year)
            set(Calendar.MONTH, month - 1)
            set(Calendar.DAY_OF_MONTH, day)
        }
        return Math.floorDiv(cal.timeInMillis, MILLIS_PER_DAY)
    }

    fun epochDayToSolar(epochDay: Long): SolarDate {
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
            timeInMillis = epochDay * MILLIS_PER_DAY
        }
        return SolarDate(
            year = cal.get(Calendar.YEAR),
            month = cal.get(Calendar.MONTH) + 1,
            day = cal.get(Calendar.DAY_OF_MONTH),
        )
    }
}
