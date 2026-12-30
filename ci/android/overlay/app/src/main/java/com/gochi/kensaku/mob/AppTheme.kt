package com.gochi.kensaku.mob

import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Build
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge

/**
 * The app theme as the native shell needs it: window background and system-bar
 * icon colour. Remembered so the next launch paints the right background
 * before the web UI exists. Until the app has a theme it follows the system.
 */
object AppTheme {
  private const val PREFS = "kensaku-ui"
  private const val KEY_DARK = "dark"
  private const val BACKGROUND_DARK = 0xFF0B0B0C.toInt()
  private const val BACKGROUND_LIGHT = 0xFFFBFBFD.toInt()

  fun isDark(context: Context): Boolean {
    val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    if (prefs.contains(KEY_DARK)) return prefs.getBoolean(KEY_DARK, true)
    val night = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
    return night == Configuration.UI_MODE_NIGHT_YES
  }

  fun background(context: Context): Int =
    if (isDark(context)) BACKGROUND_DARK else BACKGROUND_LIGHT

  /** Paints the window and its system bars. Must run on the UI thread. */
  fun apply(activity: ComponentActivity) {
    val style = if (isDark(activity)) {
      SystemBarStyle.dark(Color.TRANSPARENT)
    } else {
      // The second scrim is for old versions that cannot draw dark icons.
      SystemBarStyle.light(Color.TRANSPARENT, Color.argb(0x80, 0x1B, 0x1B, 0x1B))
    }
    activity.enableEdgeToEdge(style, style)
    activity.window.setBackgroundDrawable(ColorDrawable(background(activity)))
  }

  /** Remembers a theme and applies it. Must run on the UI thread. */
  fun set(activity: ComponentActivity, dark: Boolean) {
    activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
      .edit().putBoolean(KEY_DARK, dark).apply()
    if (Build.VERSION.SDK_INT >= 31) {
      // The system draws the first launch frame from resources; this makes it
      // pick the light or night ones to match the app, not the phone.
      activity.getSystemService(UiModeManager::class.java)?.setApplicationNightMode(
        if (dark) UiModeManager.MODE_NIGHT_YES else UiModeManager.MODE_NIGHT_NO
      )
    }
    apply(activity)
  }
}
