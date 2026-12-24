package com.gochi.kensaku.mob

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONObject
import java.io.File
import java.util.concurrent.TimeUnit

/** Durable scheduling entry point, called after the app's configuration loads. */
object IndexWork {
  private const val UNIQUE_PERIODIC = "kensaku-index-reconcile"
  private const val CHANNEL = "kensaku-indexing"
  private const val NOTIFICATION_ID = 6417

  fun schedule(context: Context) {
    // The app scans when it opens; the job covers the time after that.
    val request = PeriodicWorkRequestBuilder<IndexWorker>(6, TimeUnit.HOURS)
      .setInitialDelay(6, TimeUnit.HOURS)
      .setConstraints(constraints(context))
      .build()
    WorkManager.getInstance(context).enqueueUniquePeriodicWork(
      UNIQUE_PERIODIC, ExistingPeriodicWorkPolicy.UPDATE, request,
    )
  }

  /** Debug-only trigger for the emulator tests. */
  fun enqueueTest(context: Context, delaySeconds: Long) {
    val request = OneTimeWorkRequestBuilder<IndexWorker>()
      .setInitialDelay(delaySeconds, TimeUnit.SECONDS)
      .setConstraints(constraints(context))
      .build()
    WorkManager.getInstance(context).enqueue(request)
  }

  private fun constraints(context: Context): Constraints = Constraints.Builder()
    .setRequiresBatteryNotLow(true)
    .setRequiresStorageNotLow(true)
    .setRequiresCharging(crawlMode(context) == "eco")
    .build()

  internal fun isSetupComplete(context: Context): Boolean = try {
    JSONObject(File(context.filesDir, "kensaku/config.json").readText())
      .optBoolean("is_setup_complete", false)
  } catch (_: Exception) {
    false
  }

  internal fun crawlMode(context: Context): String = try {
    JSONObject(File(context.filesDir, "kensaku/config.json").readText())
      .optString("crawl_mode", "balanced")
  } catch (_: Exception) {
    "balanced"
  }
}

class IndexWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
  override fun doWork(): Result {
    if (!IndexWork.isSetupComplete(applicationContext)) {
      Log.i("KensakuIndexWork", "setup incomplete; no indexing work")
      return Result.success()
    }
    if (!Environment.isExternalStorageManager()) {
      Log.w("KensakuIndexWork", "storage permission missing; reconcile deferred")
      return Result.retry()
    }
    val eco = IndexWork.crawlMode(applicationContext) == "eco"
    if (eco && !isCharging()) {
      Log.i("KensakuIndexWork", "Eco mode waits for charging")
      return Result.retry()
    }
    return try {
      goForeground()
      Log.i("KensakuIndexWork", "background reconcile started")
      val external = applicationContext.getExternalFilesDir(null)?.absolutePath ?: ""
      val ok = runNativeIndex(applicationContext.filesDir.absolutePath, external)
      if (ok) {
        Log.i("KensakuIndexWork", "background reconcile completed")
        Result.success()
      } else {
        Log.w("KensakuIndexWork", "background reconcile failed or cancelled")
        if (isStopped) Result.failure() else Result.retry()
      }
    } catch (error: Exception) {
      Log.e("KensakuIndexWork", "background reconcile failed", error)
      Result.retry()
    }
  }

  /**
   * Lifts the 10 minute limit of a job. Android 12 and later refuse it while
   * the app is closed; the scan is incremental, so the next run goes on from
   * where a stopped one ended.
   */
  private fun goForeground() {
    try {
      setForegroundAsync(foregroundInfo()).get(10, TimeUnit.SECONDS)
    } catch (error: Exception) {
      Log.i("KensakuIndexWork", "running as a plain job: ${error.cause ?: error}")
    }
  }

  private fun isCharging(): Boolean {
    val battery = applicationContext.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
    val status = battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_STATUS)
    if (status == BatteryManager.BATTERY_STATUS_CHARGING ||
        status == BatteryManager.BATTERY_STATUS_FULL) return true
    val intent = applicationContext.registerReceiver(
      null, IntentFilter(Intent.ACTION_BATTERY_CHANGED),
    )
    val stickyStatus = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
    return stickyStatus == BatteryManager.BATTERY_STATUS_CHARGING ||
      stickyStatus == BatteryManager.BATTERY_STATUS_FULL
  }

  private fun foregroundInfo(): ForegroundInfo {
    val manager = applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    if (Build.VERSION.SDK_INT >= 26) {
      manager.createNotificationChannel(
        NotificationChannel("kensaku-indexing", "Background indexing", NotificationManager.IMPORTANCE_LOW),
      )
    }
    val notification: Notification = NotificationCompat.Builder(applicationContext, "kensaku-indexing")
      .setSmallIcon(android.R.drawable.stat_notify_sync)
      .setContentTitle("Kensaku")
      .setContentText("Indexing files in the background")
      .setOngoing(true)
      .setOnlyAlertOnce(true)
      .build()
    return if (Build.VERSION.SDK_INT >= 29) {
      ForegroundInfo(6417, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
    } else {
      ForegroundInfo(6417, notification)
    }
  }

  private external fun runNativeIndex(filesDir: String, externalDir: String): Boolean

  companion object {
    init { System.loadLibrary("kensaku_lib") }
  }
}
