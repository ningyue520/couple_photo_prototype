package android.media

import java.io.File

class MediaMetadataRetriever {
    companion object {
        const val METADATA_KEY_DURATION = 9
        const val METADATA_KEY_HAS_AUDIO = 16
        const val METADATA_KEY_HAS_VIDEO = 17
        const val METADATA_KEY_VIDEO_WIDTH = 18
        const val METADATA_KEY_VIDEO_HEIGHT = 19

        @Volatile
        var nextOverride: ((File) -> Map<Int, String?>)? = null
    }

    private var file: File? = null

    fun setDataSource(path: String) {
        val target = File(path)
        require(target.isFile && target.length() >= 32L) { "Invalid test media file" }
        file = target
    }

    fun extractMetadata(keyCode: Int): String? {
        val f = file ?: return null
        val custom = nextOverride
        if (custom != null) {
            return custom(f)[keyCode]
        }
        return when (keyCode) {
            METADATA_KEY_HAS_VIDEO -> "yes"
            METADATA_KEY_VIDEO_WIDTH -> "1080"
            METADATA_KEY_VIDEO_HEIGHT -> "1440"
            METADATA_KEY_DURATION -> "1850"
            METADATA_KEY_HAS_AUDIO -> "yes"
            else -> null
        }
    }

    fun release() {
        file = null
    }
}
