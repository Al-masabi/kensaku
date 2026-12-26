package com.gochi.kensaku

import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.content.res.ColorStateList
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Process
import android.os.SystemClock
import android.system.Os
import android.util.Log
import android.view.Gravity
import android.view.ViewGroup
import android.webkit.WebSettings
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.ProgressBar
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.gochi.kensaku.mob.AppTheme
import com.gochi.kensaku.mob.IndexWork
import kotlin.concurrent.thread

/**
 * Replaces the template activity to cover two gaps:
 *
 *  - The Rust core opens its indexes before it creates the webview, so the
 *    activity used to be an empty window meanwhile. It shows a native loading
 *    screen instead; wry swaps it out with `setContentView(webview)`.
 *  - The app draws edge to edge, and `env(safe-area-inset-*)` only reports
 *    display cutouts on many WebView versions, so the UI slid under the status
 *    bar. The system bars and the keyboard are padded natively instead, and
 *    the insets are consumed so CSS never adds them a second time.
 */
class MainActivity : TauriActivity() {

  private val batteryReceiver = object : BroadcastReceiver() {
    override fun onReceive(context: android.content.Context?, intent: Intent?) {
      if (intent?.action != Intent.ACTION_BATTERY_CHANGED) return
      publishBattery(discharging(intent), "broadcast")
    }
  }

  /** True when the phone runs on its own battery. */
  private fun discharging(intent: Intent): Boolean {
    val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_UNKNOWN)
    return status != BatteryManager.BATTERY_STATUS_CHARGING &&
      status != BatteryManager.BATTERY_STATUS_FULL
  }

  /**
   * The charging state right now, or null when Android will not say (in which
   * case the Rust core keeps its fail-soft default of "on power").
   *
   * A null receiver reads the sticky broadcast without registering anything, so
   * this works before `super.onCreate` — no callback, no flag requirement.
   * `BatteryManager` is the fallback for a build where that read is refused.
   */
  private fun currentBattery(): Boolean? {
    val sticky = runCatching {
      registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    }.getOrNull()
    if (sticky != null) return discharging(sticky)
    if (Build.VERSION.SDK_INT < 26) return null
    val manager = getSystemService(android.content.Context.BATTERY_SERVICE) as? BatteryManager
    return when (manager?.getIntProperty(BatteryManager.BATTERY_PROPERTY_STATUS)) {
      BatteryManager.BATTERY_STATUS_CHARGING, BatteryManager.BATTERY_STATUS_FULL -> false
      BatteryManager.BATTERY_STATUS_DISCHARGING,
      BatteryManager.BATTERY_STATUS_NOT_CHARGING -> true
      else -> null
    }
  }

  /**
   * Publishes the state for the Rust core, which reads this variable in
   * `util/power.rs` (`on_battery`). Eco mode paces the crawl off it, so it has
   * to be right before the first scan starts — the broadcast below arrives
   * after `super.onCreate`, i.e. after Rust is already running.
   */
  private fun publishBattery(onBattery: Boolean, source: String) {
    Os.setenv("KENSAKU_ANDROID_ON_BATTERY", onBattery.toString(), true)
    Log.i("KensakuBoot", "battery on ${if (onBattery) "battery" else "power"} ($source)")
  }

  override fun onCreate(savedInstanceState: Bundle?) {
    Log.i("KensakuBoot", "activity created")
    exportLaunchTimes()
    startWebViewEngine()
    AppTheme.apply(this)
    // Read by `android_files_dir` in config.rs, so these must be set before
    // super.onCreate starts Rust.
    Os.setenv("KENSAKU_ANDROID_FILES_DIR", filesDir.path, true)
    getExternalFilesDir(null)?.let { Os.setenv("KENSAKU_ANDROID_EXTERNAL_DIR", it.path, true) }
    // Same rule as the paths above: set before `super.onCreate` starts Rust, so
    // the first scan already knows whether the charger is plugged in.
    currentBattery()?.let { publishBattery(it, "before Rust starts") }
    super.onCreate(savedInstanceState)
    val batteryFilter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
    val initialBattery = if (Build.VERSION.SDK_INT >= 33) {
      registerReceiver(batteryReceiver, batteryFilter, android.content.Context.RECEIVER_NOT_EXPORTED)
    } else {
      registerReceiver(batteryReceiver, batteryFilter)
    }
    batteryReceiver.onReceive(this, initialBattery)
    setContentView(loadingView())
    // The main thread is free from here on; the webview is built on it.
    if (Build.VERSION.SDK_INT >= 29) {
      window.decorView.viewTreeObserver.registerFrameCommitCallback { mark("loading screen drawn") }
    }
    ViewCompat.setOnApplyWindowInsetsListener(findViewById(android.R.id.content)) { view, insets ->
      val bars = insets.getInsets(
        WindowInsetsCompat.Type.systemBars() or
          WindowInsetsCompat.Type.displayCutout() or
          WindowInsetsCompat.Type.ime()
      )
      view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
      WindowInsetsCompat.CONSUMED
    }
    mark("activity ready")
  }

  /**
   * The first webview of a process loads the whole browser engine. Rust only
   * asks for it once the index is open, so start the engine meanwhile. Asking
   * for the user agent does that and creates no webview.
   */
  private fun startWebViewEngine() {
    thread(name = "webview-engine") {
      runCatching { WebSettings.getDefaultUserAgent(applicationContext) }
        .onFailure { Log.w("KensakuBoot", "webview engine: $it") }
      mark("webview engine started")
    }
  }

  /** Adds a step to the startup timings; recorded in crashlog.rs. */
  private fun mark(name: String) {
    Log.i("KensakuBoot", name)
    runCatching { bootMark(name, SystemClock.elapsedRealtime()) }
  }

  private external fun bootMark(name: String, elapsedRealtimeMs: Long)

  /** For the startup timings on the Health page; read in crashlog.rs. */
  private fun exportLaunchTimes() {
    val now = SystemClock.elapsedRealtime()
    val requested =
      if (Build.VERSION.SDK_INT >= 33) Process.getStartRequestedElapsedRealtime()
      else Process.getStartElapsedRealtime()
    // A process that was already alive (background work) did not start for this
    // launch, so the wait begins with the activity.
    val start = if (now - requested in 0..30_000) requested else now
    Os.setenv("KENSAKU_ANDROID_START_MS", start.toString(), true)
    Os.setenv("KENSAKU_ANDROID_ACTIVITY_MS", now.toString(), true)
  }

  override fun onDestroy() {
    runCatching { unregisterReceiver(batteryReceiver) }
    super.onDestroy()
  }

  override fun onWebViewCreate(webView: WebView) {
    super.onWebViewCreate(webView)
    mark("webview created")
    // The next background job is hours away; the page comes first.
    webView.postDelayed({ IndexWork.schedule(applicationContext) }, 5_000)
    // A webview is white until its first paint.
    webView.setBackgroundColor(AppTheme.background(this))
  }

  private fun loadingView(): FrameLayout {
    val spinner = ProgressBar(this)
    val tint = if (AppTheme.isDark(this)) 0xFFE8E8EC.toInt() else 0xFF3A3A40.toInt()
    spinner.indeterminateTintList = ColorStateList.valueOf(tint)
    val size = (32 * resources.displayMetrics.density).toInt()
    return FrameLayout(this).apply {
      layoutParams = ViewGroup.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        ViewGroup.LayoutParams.MATCH_PARENT
      )
      setBackgroundColor(AppTheme.background(this@MainActivity))
      addView(spinner, FrameLayout.LayoutParams(size, size, Gravity.CENTER))
    }
  }
}
