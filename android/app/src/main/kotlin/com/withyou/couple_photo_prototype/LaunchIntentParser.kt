package com.withyou.couple_photo_prototype

import android.content.Intent
import android.net.Uri
import android.os.Build

/**
 * 原生生态零摩擦直达纯逻辑解析与安全校验规则（零 Android 依赖，支持 JVM 单测）。
 *
 * 覆盖三类离线生态入口：
 * 1. 桌面 App Shortcuts（快速导入 / 时光重拍 / 隐私暗室 / 时光胶囊）；
 * 2. 系统分享收图（`ACTION_SEND` / `ACTION_SEND_MULTIPLE`，严格限定 image MIME 类型且禁止网络 URI 与路径穿越）；
 * 3. 桌面小组件单图 Deep-link（`withyou_photo_id` / `withyou_album_id` / `withyou_tab`）。
 */
object LaunchIntentRules {
    const val TYPE_SHARE_IMAGES = "share_images"
    const val TYPE_SHORTCUT = "shortcut"
    const val TYPE_WIDGET_DEEPLINK = "widget_deeplink"

    const val SHORTCUT_QUICK_IMPORT = "quick_import"
    const val SHORTCUT_TIME_FRAME_CAMERA = "time_frame_camera"
    const val SHORTCUT_PRIVATE_VAULT = "private_vault"
    const val SHORTCUT_TIME_CAPSULE = "time_capsule"

    const val ACTION_SHORTCUT_QUICK_IMPORT = "com.withyou.couple_photo_prototype.SHORTCUT_QUICK_IMPORT"
    const val ACTION_SHORTCUT_TIME_FRAME_CAMERA = "com.withyou.couple_photo_prototype.SHORTCUT_TIME_FRAME_CAMERA"
    const val ACTION_SHORTCUT_PRIVATE_VAULT = "com.withyou.couple_photo_prototype.SHORTCUT_PRIVATE_VAULT"
    const val ACTION_SHORTCUT_TIME_CAPSULE = "com.withyou.couple_photo_prototype.SHORTCUT_TIME_CAPSULE"

    const val EXTRA_SHORTCUT_ID = "withyou_shortcut_id"
    const val ACTION_SEND = "android.intent.action.SEND"
    const val ACTION_SEND_MULTIPLE = "android.intent.action.SEND_MULTIPLE"

    const val COLOR_MODE_DEFAULT = "default"
    const val COLOR_MODE_WIDE = "wide"
    const val COLOR_MODE_HDR = "hdr"

    const val MAX_SHARED_IMAGE_URIS = 40

    private val ACTION_TO_SHORTCUT = mapOf(
        ACTION_SHORTCUT_QUICK_IMPORT to SHORTCUT_QUICK_IMPORT,
        ACTION_SHORTCUT_TIME_FRAME_CAMERA to SHORTCUT_TIME_FRAME_CAMERA,
        ACTION_SHORTCUT_PRIVATE_VAULT to SHORTCUT_PRIVATE_VAULT,
        ACTION_SHORTCUT_TIME_CAPSULE to SHORTCUT_TIME_CAPSULE,
    )

    private val SHORTCUT_TO_ACTION = mapOf(
        SHORTCUT_QUICK_IMPORT to ACTION_SHORTCUT_QUICK_IMPORT,
        SHORTCUT_TIME_FRAME_CAMERA to ACTION_SHORTCUT_TIME_FRAME_CAMERA,
        SHORTCUT_PRIVATE_VAULT to ACTION_SHORTCUT_PRIVATE_VAULT,
        SHORTCUT_TIME_CAPSULE to ACTION_SHORTCUT_TIME_CAPSULE,
    )

    fun normalizeColorMode(raw: String?): String = when (raw?.trim()?.lowercase()) {
        COLOR_MODE_HDR, "ultra_hdr", "ultrahdr" -> COLOR_MODE_HDR
        COLOR_MODE_WIDE, "wide_color", "p3", "display_p3" -> COLOR_MODE_WIDE
        else -> COLOR_MODE_DEFAULT
    }

    private const val APP_PACKAGE_NAME = "com.withyou.couple_photo_prototype"

    /**
     * 安全单轮百分号解码（不将 `+` 误转空格，保留合法字符；非法 `%` 原样保留供后续规则拒绝）。
     */
    internal fun percentDecodeOnce(input: String): String {
        if (!input.contains('%')) return input
        val sb = StringBuilder(input.length)
        var i = 0
        while (i < input.length) {
            val ch = input[i]
            if (ch == '%' && i + 2 < input.length) {
                val hi = hexDigit(input[i + 1])
                val lo = hexDigit(input[i + 2])
                if (hi >= 0 && lo >= 0) {
                    val decodedByte = (hi shl 4) or lo
                    sb.append(decodedByte.toChar())
                    i += 3
                    continue
                }
            }
            sb.append(ch)
            i++
        }
        return sb.toString()
    }

    private fun hexDigit(ch: Char): Int = when (ch) {
        in '0'..'9' -> ch.code - '0'.code
        in 'a'..'f' -> ch.code - 'a'.code + 10
        in 'A'..'F' -> ch.code - 'A'.code + 10
        else -> -1
    }

    /**
     * 离线安全 URI 校验（纵深防御 Confused Deputy 与编码绕过）：
     * - 仅放行本地相册 `content://` 或外部安全 `file://`；
     * - 严格拒绝 `\u0000` / `%00` / 控制字符 / `\` / `%5c`；
     * - 对原串及最多 2 轮 URL 解码后的全部视图双检：阻断 `..` 路径穿越、`/data/data/`、
     *   `/data/user/`、`/data/user_de/`、系统敏感目录、本应用私有沙盒与自引用 `fileprovider`，
     *   以及全部暗室/密文/数据库/备份路径与后缀（防 `?query` / `#fragment` 绕过）。
     */
    fun isSafeSharedImageUri(rawUri: String?): Boolean {
        val trimmed = rawUri?.trim() ?: return false
        if (trimmed.isEmpty() || trimmed.length > 2048) return false

        val lowerRaw = trimmed.lowercase()
        val allowedScheme = lowerRaw.startsWith("content://") || lowerRaw.startsWith("file://")
        if (!allowedScheme) return false

        // 原始串先行拦截空字节、控制字符、反斜杠及其百分号编码
        if (containsUnsafeControlOrBackslash(lowerRaw) ||
            lowerRaw.contains("%00") ||
            lowerRaw.contains("%5c")
        ) {
            return false
        }

        // 最多执行 2 轮百分号解码，彻底封堵单重/双重 URL 编码绕过（如 %2fprivate_vault%2f、%252e%252e）
        val decoded1 = percentDecodeOnce(trimmed)
        val decoded2 = percentDecodeOnce(decoded1)
        val views = listOf(lowerRaw, decoded1.lowercase(), decoded2.lowercase())

        for (view in views) {
            if (containsUnsafeControlOrBackslash(view)) return false
            if (view.contains("%00") || view.contains("%5c")) return false
            if (view.contains("..")) return false

            // 严禁读取本应用私有沙盒、任何 Android /data 私有目录或自引用 FileProvider（防 Confused Deputy）
            if (view.contains(APP_PACKAGE_NAME) ||
                view.contains("/data/data/") ||
                view.contains("/data/user/") ||
                view.contains("/data/user_de/") ||
                view.contains("/data/misc/") ||
                view.contains("/data/system/") ||
                view.contains("file:///data/") ||
                view.contains("file://localhost/data/") ||
                view.contains("/proc/") ||
                view.contains("/sys/") ||
                view.contains("/etc/")
            ) {
                return false
            }

            // 严禁任何暗室、状态库、备份或事务文件特征
            if (view.contains("/private_vault") ||
                view.contains("/vault_media") ||
                view.contains("/vault_thumbs") ||
                view.contains("/vault_voice_tmp") ||
                view.contains("/vault_state") ||
                view.contains("/vault_header") ||
                view.contains(".vault_") ||
                view.contains("restore_tx") ||
                view.contains("withyou_state_wal") ||
                view.contains("withyou_index")
            ) {
                return false
            }

            // 去除 ?query 与 #fragment 后核验禁止后缀，防 secret.wyvm?x=1 绕过
            val pathWithoutQuery = view.substringBefore('?').substringBefore('#')
            if (pathWithoutQuery.endsWith(".wyv") ||
                pathWithoutQuery.endsWith(".wyvm") ||
                pathWithoutQuery.endsWith(".enc") ||
                pathWithoutQuery.endsWith(".withyou") ||
                pathWithoutQuery.endsWith(".withyou-album") ||
                pathWithoutQuery.endsWith(".withyou-capsule") ||
                pathWithoutQuery.endsWith(".db") ||
                pathWithoutQuery.endsWith(".db-wal") ||
                pathWithoutQuery.endsWith(".db-shm") ||
                pathWithoutQuery.endsWith(".json") ||
                pathWithoutQuery.endsWith(".bak") ||
                pathWithoutQuery.endsWith(".tmp") ||
                pathWithoutQuery.endsWith(".part")
            ) {
                return false
            }

            // 对 file:// 额外限制 host 必须为空或 localhost，且路径以 / 开头
            if (view.startsWith("file://")) {
                val afterScheme = view.removePrefix("file://")
                val validLocalFile = afterScheme.startsWith("/") || afterScheme.startsWith("localhost/")
                if (!validLocalFile) return false
            }
        }
        return true
    }

    private fun containsUnsafeControlOrBackslash(text: String): Boolean {
        for (ch in text) {
            if (ch == '\\' || ch.code < 0x20 || ch.code == 0x7F) return true
        }
        return false
    }

    fun isImageMimeType(mimeType: String?): Boolean {
        val clean = mimeType?.trim()?.lowercase() ?: return false
        return clean == "image/*" || clean.startsWith("image/")
    }

    /**
     * 纯函数解析启动/唤醒事件载荷（统一输出供 Flutter `system_ux` 与 `launch_intents` 消费）。
     */
    fun parsePayload(
        action: String?,
        mimeType: String?,
        shortcutExtra: String?,
        sharedUris: List<String>,
        isWidgetDeepLink: Boolean,
        widgetTab: String?,
        widgetAlbumId: String?,
        widgetPhotoId: String?,
    ): Map<String, Any?>? {
        // 1. 桌面 App Shortcuts
        val normalizedAction = action?.trim().orEmpty()
        val normalizedShortcutExtra = shortcutExtra?.trim()?.lowercase().orEmpty()
        val resolvedShortcut = ACTION_TO_SHORTCUT[normalizedAction]
            ?: SHORTCUT_TO_ACTION.keys.firstOrNull { it == normalizedShortcutExtra }
        if (resolvedShortcut != null) {
            val resolvedAction = SHORTCUT_TO_ACTION[resolvedShortcut] ?: normalizedAction
            return linkedMapOf(
                "type" to TYPE_SHORTCUT,
                "shortcut" to resolvedShortcut,
                "action" to resolvedAction,
            )
        }

        // 2. 系统分享收图（ACTION_SEND / ACTION_SEND_MULTIPLE，严格 image/* 离线安全过滤）
        if (normalizedAction == ACTION_SEND || normalizedAction == ACTION_SEND_MULTIPLE) {
            val mimeAllowed = mimeType.isNullOrBlank() || isImageMimeType(mimeType)
            if (mimeAllowed) {
                val cleanUris = LinkedHashSet<String>()
                for (raw in sharedUris) {
                    val u = raw.trim()
                    if (isSafeSharedImageUri(u)) {
                        cleanUris.add(u)
                        if (cleanUris.size >= MAX_SHARED_IMAGE_URIS) break
                    }
                }
                if (cleanUris.isNotEmpty()) {
                    return linkedMapOf(
                        "type" to TYPE_SHARE_IMAGES,
                        "uris" to cleanUris.toList(),
                        "mimeType" to (mimeType?.trim()?.takeIf { it.isNotEmpty() } ?: "image/*"),
                    )
                }
            }
            return null
        }

        // 3. 桌面小组件单图 Deep-link
        val cleanTab = widgetTab?.trim()?.takeIf { it.isNotEmpty() }
        val cleanAlbumId = widgetAlbumId?.trim()?.takeIf { it.isNotEmpty() }
        val cleanPhotoId = widgetPhotoId?.trim()?.takeIf { it.isNotEmpty() }
        if (isWidgetDeepLink || cleanPhotoId != null || cleanAlbumId != null) {
            val resolvedTab = cleanTab ?: if (cleanPhotoId != null || cleanAlbumId != null) "albums" else "moments"
            val map = linkedMapOf<String, Any?>(
                "type" to TYPE_WIDGET_DEEPLINK,
                "tab" to resolvedTab,
            )
            if (cleanAlbumId != null) map["albumId"] = cleanAlbumId
            if (cleanPhotoId != null) map["photoId"] = cleanPhotoId
            return map
        }

        return null
    }
}

/**
 * Android Intent 解析封装（隔离 Android API 差异，委托 [LaunchIntentRules] 做确定性校验）。
 */
object LaunchIntentParser {
    fun extract(intent: Intent?): Map<String, Any?>? {
        if (intent == null) return null
        val action = intent.action
        val mimeType = intent.type
        val shortcutExtra = intent.getStringExtra(LaunchIntentRules.EXTRA_SHORTCUT_ID)
        val uris = ArrayList<String>()

        if (action == Intent.ACTION_SEND) {
            val singleUri: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
            }
            singleUri?.toString()?.let { uris.add(it) }
            appendClipDataUris(intent, uris)
        } else if (action == Intent.ACTION_SEND_MULTIPLE) {
            val multiUris: ArrayList<Uri>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            if (multiUris != null) {
                for (i in 0 until multiUris.size) {
                    val uri: Uri? = multiUris[i]
                    if (uri != null) uris.add(uri.toString())
                }
            }
            appendClipDataUris(intent, uris)
        }

        val isWidgetDeepLink = intent.getBooleanExtra(BaseWithYouAppWidgetProvider.EXTRA_DEEPLINK, false)
        val widgetTab = intent.getStringExtra(BaseWithYouAppWidgetProvider.EXTRA_TAB)
        val widgetAlbumId = intent.getStringExtra(BaseWithYouAppWidgetProvider.EXTRA_ALBUM_ID)
        val widgetPhotoId = intent.getStringExtra(BaseWithYouAppWidgetProvider.EXTRA_PHOTO_ID)

        return LaunchIntentRules.parsePayload(
            action = action,
            mimeType = mimeType,
            shortcutExtra = shortcutExtra,
            sharedUris = uris,
            isWidgetDeepLink = isWidgetDeepLink,
            widgetTab = widgetTab,
            widgetAlbumId = widgetAlbumId,
            widgetPhotoId = widgetPhotoId,
        )
    }

    fun clearConsumedExtras(intent: Intent?) {
        if (intent == null) return
        intent.removeExtra(LaunchIntentRules.EXTRA_SHORTCUT_ID)
        if (intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.removeExtra(Intent.EXTRA_STREAM)
            intent.clipData = null
        }
    }

    private fun appendClipDataUris(intent: Intent, out: MutableList<String>) {
        val clip = intent.clipData ?: return
        for (i in 0 until clip.itemCount) {
            clip.getItemAt(i)?.uri?.toString()?.let { out.add(it) }
        }
    }
}
