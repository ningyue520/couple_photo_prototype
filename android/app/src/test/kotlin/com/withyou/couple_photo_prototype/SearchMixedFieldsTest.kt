package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Test

class SearchMixedFieldsTest {
    @Test fun mixedMetadataAndOcrReportsOcrContribution() {
        val t = SearchIndexTokenizer
        assertEquals("ocrText", t.resolveMatchedField("上海 南站", "", "上海", "", "", "", "", "", "", "南站"))
        assertEquals("ocrText", t.resolveMatchedField("2025 G1234", "", "", "", "", "", "2025", "", "", "G1234"))
        assertEquals("location", t.resolveMatchedField("上海", "", "上海", "", "", "", "", "", "", "上海"))
    }
}
