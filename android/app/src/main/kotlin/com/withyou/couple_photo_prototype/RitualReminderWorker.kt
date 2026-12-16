package com.withyou.couple_photo_prototype

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONObject
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.Calendar
import java.util.concurrent.TimeUnit

/**
 * 纯 WorkManager 离线后台任务：
 * 1. 定时刷新 2×2 / 4×2 / 4×4 桌面杂志小组件画面；
 * 2. 离线计算公历/农历纪念日 7/3/1/0 天提前提醒并弹出本地通知（绝不使用 `SCHEDULE_EXACT_ALARM`）。
 */
class RitualReminderWorker(
    appContext: Context,
    workerParams: WorkerParameters,
) : Worker(appContext, workerParams) {

    companion object {
        const val PERIODIC_WORK_NAME = "withyou_ritual_periodic_work"
        const val IMMEDIATE_WORK_NAME = "withyou_ritual_immediate_work"
        const val THEME_BOUNDARY_WORK_NAME = "withyou_ritual_theme_boundary_work"
        const val NOTIFICATION_CHANNEL_ID = "withyou_rituals_reminders"
        private const val DEDUP_PREFS_NAME = "withyou_ritual_reminder_dedup"
        private const val MAX_DEDUP_KEYS = 200
        private const val BOUNDARY_JITTER_BUFFER_MS = 2_000L

        /**
         * 计算距离下一个入昼/入夜边界点的毫秒延迟（含 2 秒缓冲避免提前 1ms 触发）；
         * 当 `dayStartMinutes == nightStartMinutes` 时无昼夜边界，返回 `null`。
         */
        fun computeNextThemeBoundaryDelayMs(
            dayStartMinutes: Int,
            nightStartMinutes: Int,
            nowMs: Long = System.currentTimeMillis(),
        ): Long? {
            val day = dayStartMinutes.coerceIn(0, WidgetSnapshotSupport.MINUTES_PER_DAY - 1)
            val night = nightStartMinutes.coerceIn(0, WidgetSnapshotSupport.MINUTES_PER_DAY - 1)
            if (day == night) return null

            val cal = Calendar.getInstance().apply { timeInMillis = nowMs }
            val currentMinuteOfDay = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE)
            val elapsedInMinuteMs = cal.get(Calendar.SECOND) * 1000L + cal.get(Calendar.MILLISECOND)
            val currentOffsetMs = currentMinuteOfDay * 60_000L + elapsedInMinuteMs
            val dayPeriodMs = WidgetSnapshotSupport.MINUTES_PER_DAY * 60_000L

            var minDelayMs = Long.MAX_VALUE
            for (boundaryMinute in listOf(day, night)) {
                val boundaryOffsetMs = boundaryMinute * 60_000L
                val rawDelay = if (boundaryOffsetMs > currentOffsetMs) {
                    boundaryOffsetMs - currentOffsetMs
                } else {
                    dayPeriodMs - currentOffsetMs + boundaryOffsetMs
                }
                if (rawDelay < minDelayMs) {
                    minDelayMs = rawDelay
                }
            }
            return (minDelayMs + BOUNDARY_JITTER_BUFFER_MS).coerceAtLeast(BOUNDARY_JITTER_BUFFER_MS)
        }

        /**
         * 当小组件未单独覆写主题且处于 `schedule` 定时昼夜模式时，按 `dayStartMinutes`/`nightStartMinutes`
         * 编排唯一一次性 `OneTimeWorkRequest(initialDelay)` 精准刷新；其他模式则取消旧边界任务。
         */
        fun scheduleThemeBoundaryIfNeeded(
            context: Context,
            snapshot: WidgetSnapshotSupport.WidgetSnapshotData,
            nowMs: Long = System.currentTimeMillis(),
        ) {
            try {
                val wm = WorkManager.getInstance(context.applicationContext)
                val shouldSchedule = !snapshot.hasThemeOverride &&
                    WidgetSnapshotSupport.normalizeScheduleMode(snapshot.themeScheduleMode) == "schedule"
                val delayMs = if (shouldSchedule) {
                    computeNextThemeBoundaryDelayMs(
                        dayStartMinutes = snapshot.dayStartMinutes,
                        nightStartMinutes = snapshot.nightStartMinutes,
                        nowMs = nowMs,
                    )
                } else {
                    null
                }
                if (delayMs == null) {
                    wm.cancelUniqueWork(THEME_BOUNDARY_WORK_NAME)
                    return
                }
                val request = OneTimeWorkRequestBuilder<RitualReminderWorker>()
                    .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
                    .setConstraints(Constraints.NONE)
                    .build()
                wm.enqueueUniqueWork(
                    THEME_BOUNDARY_WORK_NAME,
                    ExistingWorkPolicy.REPLACE,
                    request,
                )
            } catch (_: Throwable) {
            }
        }

        /** 取消已注册的定时昼夜边界刷新任务。 */
        fun cancelThemeBoundary(context: Context) {
            try {
                WorkManager.getInstance(context.applicationContext)
                    .cancelUniqueWork(THEME_BOUNDARY_WORK_NAME)
            } catch (_: Throwable) {
            }
        }

        /** 按小时注册/更新 WorkManager 周期刷新与每日提醒检查（最小间隔 1 小时，显式零联网约束）。 */
        fun schedulePeriodic(context: Context, refreshHours: Int = 6, confirm: Boolean = false): Boolean {
            return try {
                val intervalHours = refreshHours.coerceIn(1, 24).toLong()
                val request = PeriodicWorkRequestBuilder<RitualReminderWorker>(
                    intervalHours,
                    TimeUnit.HOURS,
                )
                    .setConstraints(Constraints.NONE)
                    .build()
                val operation = WorkManager.getInstance(context.applicationContext).enqueueUniquePeriodicWork(
                    PERIODIC_WORK_NAME,
                    ExistingPeriodicWorkPolicy.UPDATE,
                    request,
                )
                if (confirm) operation.result.get(15, TimeUnit.SECONDS)
                true
            } catch (_: Exception) {
                false
            }
        }

        /** 触发一次即时离线检查与小组件刷新（显式零联网约束）。 */
        fun enqueueImmediate(context: Context, confirm: Boolean = false): Boolean {
            return try {
                val request = OneTimeWorkRequestBuilder<RitualReminderWorker>()
                    .setConstraints(Constraints.NONE)
                    .build()
                val operation = WorkManager.getInstance(context.applicationContext).enqueueUniqueWork(
                    IMMEDIATE_WORK_NAME,
                    ExistingWorkPolicy.REPLACE,
                    request,
                )
                if (confirm) operation.result.get(15, TimeUnit.SECONDS)
                true
            } catch (_: Exception) {
                false
            }
        }

        /** 开机或系统时间变化后根据本地持久化配置重新挂载 WorkManager 周期任务与昼夜边界任务。 */
        fun rescheduleFromDisk(context: Context) {
            val snapshot = WithYouWidgetRenderer.readSnapshotFromDisk(context)
            schedulePeriodic(context, snapshot.refreshHours)
            scheduleThemeBoundaryIfNeeded(context, snapshot)
            enqueueImmediate(context)
        }
    }

    override fun doWork(): Result {
        return try {
            BaseWithYouAppWidgetProvider.refreshAllWidgets(applicationContext)
            dispatchDueRemindersIfPermitted(applicationContext)
            val snapshot = WithYouWidgetRenderer.readSnapshotFromDisk(applicationContext)
            scheduleThemeBoundaryIfNeeded(applicationContext, snapshot)
            Result.success()
        } catch (_: Throwable) {
            Result.success()
        }
    }

    private fun dispatchDueRemindersIfPermitted(context: Context) {
        val systemNotificationsEnabled = try {
            NotificationManagerCompat.from(context).areNotificationsEnabled()
        } catch (_: Exception) {
            false
        }
        if (!systemNotificationsEnabled) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return
        }

        val remindersFile = File(context.filesDir, WidgetSnapshotSupport.REMINDERS_FILE_NAME)
        if (!remindersFile.isFile || remindersFile.length() <= 0L) return

        val json = try {
            JSONObject(remindersFile.readText(StandardCharsets.UTF_8))
        } catch (_: Exception) {
            return
        }

        val today = LunarCalendarEngine.todayLocalSolarDate()
        val dueList = WidgetSnapshotSupport.evaluateDueReminders(json, today)
        if (dueList.isEmpty()) return

        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        ensureNotificationChannel(manager)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            (manager.getNotificationChannel(NOTIFICATION_CHANNEL_ID)?.importance ?: NotificationManager.IMPORTANCE_NONE) == NotificationManager.IMPORTANCE_NONE) return

        val prefs = context.getSharedPreferences(DEDUP_PREFS_NAME, Context.MODE_PRIVATE)
        val sentKeys = prefs.getStringSet("sent_keys", emptySet())?.toMutableSet() ?: mutableSetOf()
        var updated = false

        for (due in dueList) {
            if (sentKeys.contains(due.dedupKey)) continue
            val intent = Intent(context, MainActivity::class.java).apply {
                action = "com.withyou.couple_photo_prototype.REMINDER_${due.anniversaryId}"
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra(BaseWithYouAppWidgetProvider.EXTRA_DEEPLINK, true)
                putExtra(BaseWithYouAppWidgetProvider.EXTRA_TAB, "moments")
            }
            val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
            val pendingIntent = PendingIntent.getActivity(
                context,
                42_000 + (due.dedupKey.hashCode() and 0x0FFF),
                intent,
                piFlags,
            )

            val notification = NotificationCompat.Builder(context, NOTIFICATION_CHANNEL_ID)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(due.notificationTitle)
                .setContentText(due.notificationBody)
                .setStyle(NotificationCompat.BigTextStyle().bigText(due.notificationBody))
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()

            try {
                val notificationId = 42_000 + (due.dedupKey.hashCode() and 0x7FFF)
                VaultSecurityController.runIfGuestUnlocked(context) {
                    manager.notify(notificationId, notification)
                    sentKeys.add(due.dedupKey)
                    updated = true
                }
            } catch (_: SecurityException) {
            }
        }

        if (updated) {
            val trimmed = if (sentKeys.size > MAX_DEDUP_KEYS) {
                sentKeys.toList().takeLast(MAX_DEDUP_KEYS).toSet()
            } else {
                sentKeys
            }
            prefs.edit().putStringSet("sent_keys", trimmed).apply()
        }
    }

    private fun ensureNotificationChannel(manager: NotificationManager) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val existing = manager.getNotificationChannel(NOTIFICATION_CHANNEL_ID)
            if (existing == null) {
                val channel = NotificationChannel(
                    NOTIFICATION_CHANNEL_ID,
                    "纪念日离线提醒",
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply {
                    description = "本地离线计算的公历与农历纪念日倒数提醒"
                    enableVibration(true)
                }
                manager.createNotificationChannel(channel)
            }
        }
    }
}
