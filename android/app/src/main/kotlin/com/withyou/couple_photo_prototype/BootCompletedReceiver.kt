package com.withyou.couple_photo_prototype

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 开机、应用覆盖升级及系统时间/时区变更后，重新恢复 WorkManager 离线小组件与纪念日提醒任务。
 */
class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            action == Intent.ACTION_TIME_CHANGED ||
            action == Intent.ACTION_TIMEZONE_CHANGED ||
            action == Intent.ACTION_DATE_CHANGED
        ) {
            RitualReminderWorker.rescheduleFromDisk(context.applicationContext)
        }
    }
}
