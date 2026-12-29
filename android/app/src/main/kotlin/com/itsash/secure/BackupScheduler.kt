package com.itsash.secure

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import java.util.Calendar
import java.util.concurrent.atomic.AtomicBoolean

object BackupScheduler {
    private const val JOB_ID_PERIODIC_FALLBACK = 9681
    private const val JOB_ID_NIGHTLY_RUN = 9682
    private const val ALARM_REQ_CODE = 9680

    fun armNightly(context: Context) {
        val appCtx = context.applicationContext
        val prefs = SecurePrefs(appCtx)
        if (!prefs.isConfigured || !BackupEngine.hasPhotosPermission(appCtx)) return

        // 1. Arm Doze-aware AlarmManager wakeup for the configured nightly hour.
        val alarm = appCtx.getSystemService(AlarmManager::class.java)
        val pi = PendingIntent.getBroadcast(
            appCtx,
            ALARM_REQ_CODE,
            Intent(appCtx, AlarmReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val nextRunMs = computeNextNightMillis(prefs.nightHour)
        if (alarm != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && alarm.canScheduleExactAlarms()) {
                alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, nextRunMs, pi)
            } else {
                alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, nextRunMs, pi)
            }
        }

        // 2. Arm persisted 24h JobScheduler safety net.
        val netType = if (prefs.wifiOnly) {
            JobInfo.NETWORK_TYPE_UNMETERED
        } else {
            JobInfo.NETWORK_TYPE_ANY
        }
        val scheduler = appCtx.getSystemService(JobScheduler::class.java) ?: return
        val periodic = JobInfo.Builder(
            JOB_ID_PERIODIC_FALLBACK,
            ComponentName(appCtx, NightlyJobService::class.java),
        )
            .setRequiredNetworkType(netType)
            .setPersisted(true)
            .setPeriodic(24L * 60L * 60L * 1000L)
            .build()
        scheduler.schedule(periodic)
    }

    fun enqueueImmediateJob(context: Context) {
        val appCtx = context.applicationContext
        val prefs = SecurePrefs(appCtx)
        if (!prefs.isConfigured || !BackupEngine.hasPhotosPermission(appCtx)) return

        val netType = if (prefs.wifiOnly) {
            JobInfo.NETWORK_TYPE_UNMETERED
        } else {
            JobInfo.NETWORK_TYPE_ANY
        }
        val scheduler = appCtx.getSystemService(JobScheduler::class.java) ?: return
        val job = JobInfo.Builder(
            JOB_ID_NIGHTLY_RUN,
            ComponentName(appCtx, NightlyJobService::class.java),
        )
            .setRequiredNetworkType(netType)
            .setBackoffCriteria(15L * 60L * 1000L, JobInfo.BACKOFF_POLICY_EXPONENTIAL)
            .setMinimumLatency(0L)
            .build()
        scheduler.schedule(job)
    }

    private fun computeNextNightMillis(hourOfDay: Int): Long {
        val now = System.currentTimeMillis()
        val cal = Calendar.getInstance().apply {
            timeInMillis = now
            set(Calendar.HOUR_OF_DAY, hourOfDay.coerceIn(0, 23))
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            if (timeInMillis <= now + 30_000L) {
                add(Calendar.DAY_OF_YEAR, 1)
            }
        }
        return cal.timeInMillis
    }
}

class NightlyJobService : JobService() {
    private val cancelled = AtomicBoolean(false)

    override fun onStartJob(params: JobParameters): Boolean {
        cancelled.set(false)
        val power = getSystemService(PowerManager::class.java)
        val wakeLock = power?.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "secure:NightlyBackupWakeLock",
        )?.apply {
            setReferenceCounted(false)
            acquire(30L * 60L * 1000L)
        }

        Thread {
            try {
                val clean = BackupEngine.runBackupBlocking(applicationContext) { cancelled.get() }
                jobFinished(params, !clean)
            } finally {
                runCatching {
                    if (wakeLock?.isHeld == true) wakeLock.release()
                }
            }
        }.start()

        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        cancelled.set(true)
        return true
    }
}

class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        BackupScheduler.armNightly(context)
        BackupScheduler.enqueueImmediateJob(context)
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        BackupScheduler.armNightly(context)
    }
}
