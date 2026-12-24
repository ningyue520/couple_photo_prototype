package com.withyou.couple_photo_prototype

import org.junit.Assert.*
import org.junit.Test

class PinchFeedbackTest {
    @Test
    fun pinchLeadsWithFullClickWithoutChangingOtherCues() {
        val normal = HapticCueCatalog.specFor("detent_snap")!!
        val snap = HapticCueCatalog.specFor("detent_snap", pinch = true)!!
        assertNotEquals(normal.wireName, snap.wireName)
        assertEquals(normal.minIntervalMs, snap.minIntervalMs)
        assertEquals(HapticCueCatalog.PrimitiveKind.TICK, normal.primitives.first().kind)
        assertEquals(HapticCueCatalog.PrimitiveKind.CLICK, snap.primitives.first().kind)
        assertEquals(1f, snap.primitives.first().scale, 0f)
        assertEquals(255, snap.fallback.amplitudes[1])
        assertTrue(snap.fallback.amplitudes.last() < snap.fallback.amplitudes[1])
        for (name in HapticCueCatalog.ALL_CUE_NAMES - "detent_snap") {
            assertSame(HapticCueCatalog.specFor(name), HapticCueCatalog.specFor(name, true))
        }
        assertNull(HapticCueCatalog.specFor("unknown", true))
    }
}
