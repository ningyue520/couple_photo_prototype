package com.withyou.couple_photo_prototype

import android.Manifest
import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.system.Os
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.concurrent.Executors

/**
 * 桌面杂志小组件与离线纪念日提醒通道控制器（`couple_photo_prototype/rituals_widget`）。
 *
 * 契约：
 * - `syncWidgetSnapshot`
 * - `requestPinWidget({size: "2x2"|"4x2"|"4x4"}) -> {supported, requested}`
 * - `scheduleReminders({coupleLabel, anniversaries})`
 * - `requestNotificationPermission() -> Boolean`
 * - `consumePendingDeepLink() -> Map?`
 */
class RitualsWidgetController(
    private val activity: Activity,
    private val storageGate: StorageMaintenanceGate,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/rituals_widget"
        const val REQUEST_NOTIFICATION_PERMISSION = 7611
        private val worker = Executors.newSingleThreadExecutor()
        private val mainHandler = Handler(Looper.getMainLooper())
    }

    private var pendingNotifResult: MethodChannel.Result? = null
    @Volatile
    private var pendingDeepLink: Map<String, Any?>? = null
    @Volatile
    private var onDeepLinkConsumedListener: (() -> Unit)? = null
    @Volatile
    private var disposed = false

    fun setOnDeepLinkConsumedListener(listener: (() -> Unit)?) {
        onDeepLinkConsumedListener = listener
    }

    fun clearPendingDeepLink() {
        pendingDeepLink = null
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "syncWidgetSnapshot" -> handleSyncWidgetSnapshot(call.arguments, result)
            "scheduleReminders" -> handleScheduleReminders(call.arguments, result)
            "requestPinWidget" -> {
                val size = call.argument<String>("size")
                handleRequestPinWidget(size, result)
            }
            "requestNotificationPermission" -> handleRequestNotificationPermission(result)
            "consumePendingDeepLink" -> {
                val consumed = pendingDeepLink
                pendingDeepLink = null
                if (consumed != null) {
                    onDeepLinkConsumedListener?.invoke()
                }
                result.success(consumed)
            }
            else -> result.notImplemented()
        }
    }

    fun captureDeepLinkFromIntent(intent: Intent?) {
        if (intent == null) return
        if (!intent.getBooleanExtra(BaseWithYouAppWidgetProvider.EXTRA_DEEPLINK, false)) return
        val map = mutableMapOf<String, Any?>()
        intent.getStringExtra(BaseWithYouAppWidgetProvider.EXTRA_TAB)?.trim()?.takeIf { it.isNotEmpty() }?.let {
            map["tab"] = it
        }
        intent.getStringExtra(BaseWithYouAppWidgetProvider.EXTRA_ALBUM_ID)?.trim()?.takeIf { it.isNotEmpty() }?.let {
            map["albumId"] = it
        }
        intent.getStringExtra(BaseWithYouAppWidgetProvider.EXTRA_PHOTO_ID)?.trim()?.takeIf { it.isNotEmpty() }?.let {
            map["photoId"] = it
        }
        if (map.isNotEmpty()) {
            pendingDeepLink = map
        }
        // 清理已消费的 extras 防止配置变更重复触发
        intent.removeExtra(BaseWithYouAppWidgetProvider.EXTRA_DEEPLINK)
        intent.removeExtra(BaseWithYouAppWidgetProvider.EXTRA_TAB)
        intent.removeExtra(BaseWithYouAppWidgetProvider.EXTRA_ALBUM_ID)
        intent.removeExtra(BaseWithYouAppWidgetProvider.EXTRA_PHOTO_ID)
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_NOTIFICATION_PERMISSION) return false
        val pending = pendingNotifResult ?: return true
        pendingNotifResult = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        pending.success(granted)
        return true
    }

    /** 整库恢复后安全清空派生小组件缓存与旧提醒缓存，并立即刷新桌面小组件为空安全态等待 Dart 重建。 */
    fun onBackupRestored() {
        val appContext = activity.applicationContext
        worker.execute {
            try {
                WithYouWidgetRenderer.clearWidgetThumbs(appContext)
                File(appContext.filesDir, WidgetSnapshotSupport.SNAPSHOT_FILE_NAME).delete()
                File(appContext.filesDir, WidgetSnapshotSupport.REMINDERS_FILE_NAME).delete()
                BaseWithYouAppWidgetProvider.refreshAllWidgets(appContext)
                RitualReminderWorker.schedulePeriodic(appContext, 6)
                RitualReminderWorker.cancelThemeBoundary(appContext)
            } catch (_: Exception) {
            }
        }
    }

    fun dispose() {
        disposed = true
        pendingNotifResult?.let {
            try {
                it.success(false)
            } catch (_: Exception) {
            }
        }
        pendingNotifResult = null
    }

    private fun handleSyncWidgetSnapshot(rawArgs: Any?, result: MethodChannel.Result) {
        val rawJson = toJsonObject(rawArgs)
        val appContext = activity.applicationContext
        worker.execute {
            val ok = try {
                val sanitized = WidgetSnapshotSupport.sanitizeSnapshotJson(rawJson)
                val targetFile = File(appContext.filesDir, WidgetSnapshotSupport.SNAPSHOT_FILE_NAME)
                storageGate.withSharedAccess {
                    writeFileAtomic(targetFile, sanitized.toString())
                }
                val parsed = WidgetSnapshotSupport.parseSnapshot(sanitized)
                WithYouWidgetRenderer.syncThumbCacheForSnapshot(appContext, parsed)
                BaseWithYouAppWidgetProvider.refreshAllWidgets(appContext)
                RitualReminderWorker.schedulePeriodic(appContext, parsed.refreshHours)
                RitualReminderWorker.scheduleThemeBoundaryIfNeeded(appContext, parsed)
                true
            } catch (error: Exception) {
                ErrorClassifier.DiagnosticRing.record(
                    "rituals_widget",
                    "sync_snapshot",
                    ErrorClassifier.classify(error),
                )
                false
            }
            postResult(result, ok)
        }
    }

    private fun handleScheduleReminders(rawArgs: Any?, result: MethodChannel.Result) {
        val rawJson = toJsonObject(rawArgs)
        val appContext = activity.applicationContext
        worker.execute {
            val ok = try {
                val targetFile = File(appContext.filesDir, WidgetSnapshotSupport.REMINDERS_FILE_NAME)
                storageGate.withSharedAccess {
                    writeFileAtomic(targetFile, rawJson.toString())
                }
                val snapshot = WithYouWidgetRenderer.readSnapshotFromDisk(appContext)
                RitualReminderWorker.schedulePeriodic(appContext, snapshot.refreshHours)
                RitualReminderWorker.scheduleThemeBoundaryIfNeeded(appContext, snapshot)
                RitualReminderWorker.enqueueImmediate(appContext)
                true
            } catch (error: Exception) {
                ErrorClassifier.DiagnosticRing.record(
                    "rituals_widget",
                    "schedule_reminders",
                    ErrorClassifier.classify(error),
                )
                false
            }
            postResult(result, ok)
        }
    }

    private fun handleRequestPinWidget(size: String?, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success(mapOf("supported" to false, "requested" to false))
            return
        }
        try {
            val manager = AppWidgetManager.getInstance(activity)
            if (manager == null || !manager.isRequestPinAppWidgetSupported) {
                result.success(mapOf("supported" to false, "requested" to false))
                return
            }
            val providerClass = when (WidgetSnapshotSupport.WidgetSizeSpec.fromKey(size)) {
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_2X2 -> WithYouWidget2x2Provider::class.java
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X2 -> WithYouWidget4x2Provider::class.java
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X4 -> WithYouWidget4x4Provider::class.java
            }
            val component = ComponentName(activity, providerClass)
            val requested = manager.requestPinAppWidget(component, null, null)
            result.success(mapOf("supported" to true, "requested" to requested))
        } catch (_: Exception) {
            result.success(mapOf("supported" to false, "requested" to false))
        }
    }

    private fun handleRequestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        val granted = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            result.success(true)
            return
        }
        if (pendingNotifResult != null) {
            result.success(false)
            return
        }
        pendingNotifResult = result
        try {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_NOTIFICATION_PERMISSION,
            )
        } catch (_: Exception) {
            pendingNotifResult = null
            result.success(false)
        }
    }

    private fun writeFileAtomic(target: File, content: String) {
        target.parentFile?.mkdirs()
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.outputStream().use { out ->
            out.write(content.toByteArray(StandardCharsets.UTF_8))
            out.flush()
            try {
                out.fd.sync()
            } catch (_: Exception) {
            }
        }
        Os.rename(tmp.absolutePath, target.absolutePath)
    }

    private fun toJsonObject(raw: Any?): JSONObject {
        if (raw is JSONObject) return raw
        if (raw is String) {
            return try {
                JSONObject(raw)
            } catch (_: Exception) {
                JSONObject()
            }
        }
        if (raw is Map<*, *>) {
            val obj = JSONObject()
            for ((k, v) in raw) {
                if (k != null) {
                    obj.put(k.toString(), toJsonValue(v))
                }
            }
            return obj
        }
        return JSONObject()
    }

    private fun toJsonValue(value: Any?): Any? = when (value) {
        null -> JSONObject.NULL
        is JSONObject, is JSONArray, is String, is Number, is Boolean -> value
        is Map<*, *> -> toJsonObject(value)
        is Iterable<*> -> JSONArray().apply { value.forEach { put(toJsonValue(it)) } }
        is Array<*> -> JSONArray().apply { value.forEach { put(toJsonValue(it)) } }
        else -> value.toString()
    }

    private fun postResult(result: MethodChannel.Result, value: Any?) {
        mainHandler.post {
            if (!disposed) {
                try {
                    result.success(value)
                } catch (_: Exception) {
                }
            }
        }
    }
}
