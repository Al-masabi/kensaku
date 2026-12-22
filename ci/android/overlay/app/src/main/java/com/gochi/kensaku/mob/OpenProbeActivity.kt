package com.gochi.kensaku.mob

import android.app.Activity
import android.os.Bundle
import android.util.Log

/**
 * Debug-only hook for the emulator smoke test: opens ("view") or reveals
 * ("show") a path passed as an intent extra through the same [FileOpener]
 * code the app uses. Always finishes immediately; on a release build it is
 * inert, so an exported probe can do nothing.
 *
 *   adb shell am start -n com.gochi.kensaku/com.gochi.kensaku.mob.OpenProbeActivity \
 *     -e path "/storage/emulated/0/Download/report نسخة.pdf" [-e mode show]
 */
class OpenProbeActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val debuggable =
            applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
        if (debuggable) {
            val path = intent?.getStringExtra("path")
            val mode = intent?.getStringExtra("mode") ?: "view"
            val err = when {
                path == null -> "missing"
                mode == "show" -> FileOpener.showInFolder(this, path)
                else -> FileOpener.open(this, path)
            }
            if (err == null) {
                Log.i("KensakuOpen", "ok mode=$mode path=$path")
            } else {
                Log.i("KensakuOpen", "err=$err mode=$mode path=$path")
            }
        }
        finish()
    }
}
