package com.withyou.couple_photo_prototype

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

class M5PackageSlimGateTest {
    private val app = File(".")
    private val build = app.resolve("build.gradle.kts").readText()

    @Test fun detectorStillUsesFastBoxesOnly() {
        val source = app.resolve("src/main/kotlin/com/withyou/couple_photo_prototype/OfflineVisionIndexController.kt").readText()
        for (mode in listOf("PERFORMANCE_MODE_FAST", "LANDMARK_MODE_NONE", "CONTOUR_MODE_NONE", "CLASSIFICATION_MODE_NONE")) {
            assertTrue(mode, source.contains("FaceDetectorOptions.$mode)"))
        }
    }

    @Test fun conservativeTierPreservesFastModelsAndAudio() {
        assertTrue(build.contains("orElse(\"tier1a_contours\")"))
        assertTrue(build.contains("\"tier1a_contours\" -> accurateModels + \"contours.tfl\""))
        assertTrue(build.contains("noCompress += listOf(\".ogg\", \".tflite\")"))
        val exclusions = build.substringAfter("val accurateModels").substringBefore("tasks.withType")
        for (name in listOf("fssd_25_8bit_v2.tflite", "fssd_25_8bit_gray_v2.tflite", "fssd_anchors_v2.pb",
            "MFT_fssd_fastgray.pb", "MFT_fssd_accgray.pb", "mobile_ica_8bit_with_metadata_tflite")) {
            assertTrue(name, name !in exclusions && name in build)
        }
    }
}
