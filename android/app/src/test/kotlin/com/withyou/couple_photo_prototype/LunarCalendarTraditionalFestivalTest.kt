package com.withyou.couple_photo_prototype

import com.withyou.couple_photo_prototype.LunarCalendarEngine.LunarDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LunarCalendarTraditionalFestivalTest {
    private val engine = LunarCalendarEngine

    @Test fun lastDayOfDecember() {
        for ((year, last) in listOf(2024 to 29, 2023 to 30)) {
            for (day in 28..30) {
                assertEquals(if (day == last) "除夕" else null,
                    engine.resolveTraditionalFestival(LunarDate(year, 12, day), year))
            }
        }
    }

    @Test fun regularAndLeapMonths() {
        val expected = listOf("春节", "元宵", "端午", "七夕", "中秋", "重阳", "腊八")
        val traditional = listOf("春節", "元宵", "端午", "七夕", "中秋", "重陽", "臘八")
        val dates = listOf(1 to 1, 1 to 15, 5 to 5, 7 to 7, 8 to 15, 9 to 9, 12 to 8)
        for ((i, pair) in dates.withIndex()) {
            val date = LunarDate(2024, pair.first, pair.second)
            assertEquals(expected[i], engine.resolveTraditionalFestival(date, 2024))
            assertEquals(traditional[i], engine.resolveTraditionalFestival(date, 2024, true))
        }
        assertNull(engine.resolveTraditionalFestival(LunarDate(2009, 5, 5, true), 2009))
        assertNull(engine.resolveTraditionalFestival(LunarDate(2023, 1, 1), 2024))
    }

    @Test fun calendarParity() {
        val digest = java.security.MessageDigest.getInstance("SHA-256")
        for (year in 1900..2100) for (month in 1..12) {
            for (leap in listOf(false, true)) for (day in 1..30) {
                if (!engine.isValidLunarDate(year, month, day, leap)) continue
                val date = LunarDate(year, month, day, leap)
                for (traditional in listOf(false, true)) {
                    val label = engine.formatLunarDate(date, true, true, traditional)
                    val festival = engine.resolveTraditionalFestival(date, year, traditional) ?: ""
                    digest.update("$label|$festival\n".toByteArray(Charsets.UTF_8))
                }
            }
        }
        assertEquals("b885de747c1f9a827fb145ea73c999df53b3dde8287553cf78da4bf76b7542f8", digest.digest().joinToString("") { "%02x".format(it) })
    }

    @Test fun traditionalDates() {
        assertEquals("農曆2024年臘月廿九",
            engine.formatLunarDate(LunarDate(2024, 12, 29), includeYear = true, traditional = true))
        assertEquals("閏五月初五", engine.formatMonthDay(5, 5, true, traditional = true))
        assertEquals("农历腊月廿九", engine.formatMonthDay(12, 29))
    }
}
