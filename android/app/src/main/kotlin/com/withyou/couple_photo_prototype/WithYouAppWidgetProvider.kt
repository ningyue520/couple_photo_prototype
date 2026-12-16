package com.withyou.couple_photo_prototype

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.widget.RemoteViews

/**
 * 桌面杂志小组件基类与三尺寸子类（2×2 / 4×2 / 4×4）。
 * 支持点击深链通过 Intent extras 传递 `albumId` / `photoId` / `tab` 到 `MainActivity`。
 */
abstract class BaseWithYouAppWidgetProvider(
    private val sizeSpec: WidgetSnapshotSupport.WidgetSizeSpec,
    private val layoutResId: Int,
) : AppWidgetProvider() {

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        val action = intent.action ?: return
        if (action == Intent.ACTION_CONFIGURATION_CHANGED) {
            val pending = goAsync()
            RitualsWidgetController.runWidgetTask { try { refreshAllWidgets(context) } finally { pending.finish() } }
        }
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val pending = goAsync()
        RitualsWidgetController.runWidgetTask {
            try {
                updateWidgets(context, appWidgetManager, appWidgetIds, sizeSpec, layoutResId)
                val snapshot = WithYouWidgetRenderer.readSnapshotFromDisk(context)
                RitualReminderWorker.scheduleThemeBoundaryIfNeeded(context, snapshot)
            } finally { pending.finish() }
        }
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        val pending = goAsync()
        RitualsWidgetController.removeDeletedWidgets(context, appWidgetIds) { pending.finish() }
    }

    companion object {
        const val EXTRA_DEEPLINK = "withyou_deeplink"
        const val EXTRA_TAB = "withyou_tab"
        const val EXTRA_ALBUM_ID = "withyou_album_id"
        const val EXTRA_PHOTO_ID = "withyou_photo_id"
        val widgetLock = Any()

        fun updateWidgets(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetIds: IntArray,
            sizeSpec: WidgetSnapshotSupport.WidgetSizeSpec,
            layoutResId: Int,
        ) = synchronized(widgetLock) {
            if (appWidgetIds.isEmpty()) return@synchronized
            val snapshot = WithYouWidgetRenderer.readSnapshotFromDisk(context)
            for (widgetId in appWidgetIds) {
                try {
                    val rendered = WithYouWidgetRenderer.render(
                        context = context,
                        sizeSpec = sizeSpec,
                        widgetId = widgetId,
                        snapshot = snapshot.overrides[widgetId]?.snapshot ?: snapshot,
                    )
                    val views = RemoteViews(context.packageName, layoutResId)
                    views.setImageViewBitmap(R.id.widget_image, rendered.bitmap)

                    val launchIntent = Intent(context, MainActivity::class.java).apply {
                        action = "com.withyou.couple_photo_prototype.WIDGET_OPEN_${sizeSpec.key}_$widgetId"
                        data = Uri.parse("withyou://widget/${sizeSpec.key}/$widgetId/${rendered.photoId ?: "home"}")
                        flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP
                        putExtra(EXTRA_DEEPLINK, true)
                        putExtra(EXTRA_TAB, rendered.tab)
                        rendered.albumId?.let { putExtra(EXTRA_ALBUM_ID, it) }
                        rendered.photoId?.let { putExtra(EXTRA_PHOTO_ID, it) }
                    }
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
                    val pendingIntent = PendingIntent.getActivity(
                        context,
                        31_000 + widgetId,
                        launchIntent,
                        flags,
                    )
                    views.setOnClickPendingIntent(R.id.widget_root, pendingIntent)
                    views.setOnClickPendingIntent(R.id.widget_image, pendingIntent)
                    appWidgetManager.updateAppWidget(widgetId, views)
                    try {
                        rendered.bitmap.recycle()
                    } catch (_: Exception) {
                    }
                } catch (_: Throwable) {
                }
            }
        }

        /** 立即刷新桌面上已添加的全部 2×2 / 4×2 / 4×4 小组件实例。 */
        fun refreshAllWidgets(context: Context) = synchronized(widgetLock) {
            val manager = AppWidgetManager.getInstance(context) ?: return@synchronized
            val entries = listOf(
                Triple(WithYouWidget2x2Provider::class.java, WidgetSnapshotSupport.WidgetSizeSpec.SIZE_2X2, R.layout.widget_withyou_2x2),
                Triple(WithYouWidget4x2Provider::class.java, WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X2, R.layout.widget_withyou_4x2),
                Triple(WithYouWidget4x4Provider::class.java, WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X4, R.layout.widget_withyou_4x4),
            )
            for ((clazz, spec, layout) in entries) {
                val ids = try {
                    manager.getAppWidgetIds(ComponentName(context, clazz))
                } catch (_: Exception) {
                    IntArray(0)
                }
                if (ids.isNotEmpty()) {
                    updateWidgets(context, manager, ids, spec, layout)
                }
            }
        }

        fun activeWidgets(context: Context): List<Pair<Int, String>> {
            val manager = AppWidgetManager.getInstance(context) ?: return emptyList()
            return listOf(
                WithYouWidget2x2Provider::class.java to "2x2",
                WithYouWidget4x2Provider::class.java to "4x2",
                WithYouWidget4x4Provider::class.java to "4x4",
            ).flatMap { (provider, size) ->
                manager.getAppWidgetIds(ComponentName(context, provider)).map { it to size }
            }.sortedBy { it.first }
        }
    }
}

class WithYouWidget2x2Provider : BaseWithYouAppWidgetProvider(
    WidgetSnapshotSupport.WidgetSizeSpec.SIZE_2X2,
    R.layout.widget_withyou_2x2,
)

class WithYouWidget4x2Provider : BaseWithYouAppWidgetProvider(
    WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X2,
    R.layout.widget_withyou_4x2,
)

class WithYouWidget4x4Provider : BaseWithYouAppWidgetProvider(
    WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X4,
    R.layout.widget_withyou_4x4,
)
