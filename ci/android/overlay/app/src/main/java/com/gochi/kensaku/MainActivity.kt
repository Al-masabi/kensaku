package com.gochi.kensaku

import android.content.res.ColorStateList
import android.os.Bundle
import android.system.Os
import android.util.Log
import android.view.Gravity
import android.view.ViewGroup
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.ProgressBar
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.gochi.kensaku.mob.AppTheme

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

  override fun onCreate(savedInstanceState: Bundle?) {
    Log.i("KensakuBoot", "activity created")
    AppTheme.apply(this)
    // Only the system can create Android/data/<package> on a fresh install, and
    // this call makes it do so. Must precede super.onCreate, which starts Rust.
    // Read by `platform_config_dir` in config.rs.
    Os.setenv("KENSAKU_ANDROID_FILES_DIR", (getExternalFilesDir(null) ?: filesDir).path, true)
    super.onCreate(savedInstanceState)
    setContentView(loadingView())
    ViewCompat.setOnApplyWindowInsetsListener(findViewById(android.R.id.content)) { view, insets ->
      val bars = insets.getInsets(
        WindowInsetsCompat.Type.systemBars() or
          WindowInsetsCompat.Type.displayCutout() or
          WindowInsetsCompat.Type.ime()
      )
      view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
      WindowInsetsCompat.CONSUMED
    }
  }

  override fun onWebViewCreate(webView: WebView) {
    super.onWebViewCreate(webView)
    Log.i("KensakuBoot", "webview created")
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
