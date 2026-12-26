// Kensaku — Android storage plugin (ANDROID_PLAN.md §3 "Phase 2 notes").
//
// Bridges to the Rust core:
//   1. checkStorage  — storage-access status (All Files Access on API 30+,
//      legacy READ_EXTERNAL_STORAGE on API 24–29).
//   2. requestStorage — opens the system screen where the user grants it
//      (the sideload "All files access" toggle on API 30+; app details below)
//      and resolves with the fresh status on return.
//   3. pickFolder    — real-path folder picker. Primary flow: the app's own
//      FolderPickerActivity (java.io.File listing — the storage root and
//      Download are selectable); fallback ACTION_OPEN_DOCUMENT_TREE, whose
//      content:// tree URI is mapped back to a filesystem path through
//      DocumentsContract and REJECTED when unmappable — the Rust walker
//      must never see content:// URIs.

package com.gochi.kensaku.mob

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResult
import app.tauri.Logger
import app.tauri.annotation.ActivityCallback
import app.tauri.annotation.Command
import app.tauri.annotation.TauriPlugin
import app.tauri.plugin.Invoke
import app.tauri.plugin.JSObject
import app.tauri.plugin.Plugin
import app.tauri.plugin.PluginManager
import java.io.File

@TauriPlugin
class StoragePlugin(private val firstActivity: Activity) : Plugin(firstActivity) {

  /**
   * The activity on screen. The plugin outlives the activity it was created
   * with: after Back, the next launch brings a new one into the same process.
   */
  private val activity: Activity
    get() = PluginManager.activity ?: firstActivity

  /**
   * Workers for OCR. Not the UI thread (a download or a recognition must never
   * block it), and not one thread either: a single worker serialized every
   * image in a scan, which is what made "reading inside documents" crawl on a
   * phone with eight cores. `TessOcr` hands each job its own engine and caps
   * them at the same number, so this pool's size is the concurrency it meant.
   */
  private val ocrWorker: java.util.concurrent.ExecutorService =
    java.util.concurrent.Executors.newFixedThreadPool(TessOcr.maxEngines())

  private fun storageStatus(): JSObject {
    val res = JSObject()
    val sdk = Build.VERSION.SDK_INT
    res.put("sdkInt", sdk)
    if (sdk >= 30) {
      res.put("mode", "all-files")
      res.put("granted", Environment.isExternalStorageManager())
    } else {
      res.put("mode", "legacy")
      val granted = activity.checkSelfPermission(
        android.Manifest.permission.READ_EXTERNAL_STORAGE
      ) == PackageManager.PERMISSION_GRANTED
      res.put("granted", granted)
    }
    return res
  }

  /** Status only — never opens a screen. */
  @Command
  fun checkStorage(invoke: Invoke) {
    try {
      invoke.resolve(storageStatus())
    } catch (ex: Exception) {
      invoke.reject(ex.message ?: "checkStorage failed")
    }
  }

  /**
   * Opens the system screen where the user grants storage access:
   * API 30+ → "All files access" toggle for this app (the primary sideload
   * flow); API 24–29 → app details (storage permission). Resolves with the
   * fresh status when the user returns.
   */
  @Command
  fun requestStorage(invoke: Invoke) {
    try {
      val intent: Intent = if (Build.VERSION.SDK_INT >= 30) {
        try {
          Intent(
            Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
            Uri.parse("package:" + activity.packageName)
          )
        } catch (ex: Exception) {
          Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
        }
      } else {
        Intent(
          Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
          Uri.parse("package:" + activity.packageName)
        )
      }
      startActivityForResult(invoke, intent, "storageSettingsResult")
    } catch (ex: Exception) {
      invoke.reject(ex.message ?: "requestStorage failed")
    }
  }

  @ActivityCallback
  fun storageSettingsResult(invoke: Invoke, result: ActivityResult) {
    // Whether or not the user toggled anything, report the fresh state.
    invoke.resolve(storageStatus())
  }

  /**
   * Real-path folder picker (the tauri-plugin-dialog folder picker does not
   * work on Android — see ANDROID_PLAN.md §3 "Phase 2 notes"). Primary flow
   * is the app's File-based FolderPickerActivity: unlike the SAF tree picker
   * it can select the shared-storage ROOT and Download. When shared storage
   * is not readable yet, falls back to ACTION_OPEN_DOCUMENT_TREE; its tree
   * URI is mapped back to a filesystem path and REJECTED when unmappable —
   * the Rust walker must never see content:// URIs.
   */
  @Command
  fun pickFolder(invoke: Invoke) {
    try {
      val args = invoke.getArgs()
      val labels = args.optJSONObject("labels")
      val root = Environment.getExternalStorageDirectory()
      if (root.isDirectory && root.canRead()) {
        val intent = Intent(activity, FolderPickerActivity::class.java)
        intent.putExtra("startPath", root.absolutePath)
        intent.putExtra("title", labels?.optString("title", "Select folder"))
        intent.putExtra("useButton", labels?.optString("useButton", "Use this folder"))
        intent.putExtra("cancelButton", labels?.optString("cancelButton", "Cancel"))
        startActivityForResult(invoke, intent, "folderPickerResult")
      } else {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        intent.addFlags(
          Intent.FLAG_GRANT_READ_URI_PERMISSION or
            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
        )
        startActivityForResult(invoke, intent, "folderPickerResult")
      }
    } catch (ex: Exception) {
      invoke.reject(ex.message ?: "pickFolder failed")
    }
  }

  @ActivityCallback
  fun folderPickerResult(invoke: Invoke, result: ActivityResult) {
    if (result.resultCode != Activity.RESULT_OK) {
      invoke.reject("cancelled")
      return
    }
    val data = result.data
    // Primary flow: the File-based picker returns a real path directly.
    val pickedPath = data?.getStringExtra("path")
    if (pickedPath != null) {
      val file = File(pickedPath)
      if (!file.isDirectory) {
        invoke.reject("Picked path is not a directory: $pickedPath")
        return
      }
      val res = JSObject()
      res.put("path", file.absolutePath)
      invoke.resolve(res)
      return
    }
    val uri: Uri? = data?.data
    if (uri == null) {
      invoke.reject("cancelled")
      return
    }
    try {
      activity.contentResolver.takePersistableUriPermission(
        uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
      )
    } catch (ex: Exception) {
      Logger.error("takePersistableUriPermission: " + (ex.message ?: "failed"))
    }
    val path = realPathFromTreeUri(uri)
    if (path == null) {
      invoke.reject(
        "This folder cannot be mapped to a filesystem path. " +
          "Pick a folder on shared storage (internal storage or SD card)."
      )
      return
    }
    val file = File(path)
    if (!file.isDirectory) {
      invoke.reject("Picked path is not a directory: $path")
      return
    }
    val res = JSObject()
    res.put("path", path)
    invoke.resolve(res)
  }

  /**
   * DocumentsContract tree document id ("primary:Docs/sub", "1234-ABCD:x",
   * "raw:/storage/...") → filesystem path, or null when unmappable. Applied
   * to the tree URI returned by ACTION_OPEN_DOCUMENT_TREE.
   */
  private fun realPathFromTreeUri(uri: Uri): String? {
    if (!DocumentsContract.isTreeUri(uri)) return null
    val docId = try {
      DocumentsContract.getTreeDocumentId(uri)
    } catch (ex: Exception) {
      return null
    }
    if (docId.startsWith("raw:")) {
      val raw = docId.substring(4)
      return if (File(raw).isDirectory) raw else null
    }
    val split = docId.split(":", limit = 2)
    val volume = split[0]
    val relative = if (split.size > 1) split[1] else ""
    val base: File = if (volume.equals("primary", ignoreCase = true)) {
      Environment.getExternalStorageDirectory()
    } else {
      val candidate = File("/storage/$volume")
      if (candidate.isDirectory) candidate else return null
    }
    val target = if (relative.isEmpty()) base else File(base, relative)
    return if (target.isDirectory) target.absolutePath else null
  }

  /**
   * Opens a file in another app through FileShareProvider (`content://` +
   * ACTION_VIEW + read grant). Rejects with a short code — "no-app" when no
   * viewer is installed, "missing" when the path does not exist.
   */
  @Command
  fun openFile(invoke: Invoke) {
    try {
      val path = invoke.getArgs().optString("path", "")
      val err = FileOpener.open(activity, path)
      if (err == null) {
        invoke.resolve(JSObject())
      } else {
        invoke.reject(err)
      }
    } catch (ex: Exception) {
      invoke.reject(ex.message ?: "openFile failed")
    }
  }

  /** Reveals a path in the system file browser. Same error codes as openFile. */
  @Command
  fun showInFolder(invoke: Invoke) {
    try {
      val path = invoke.getArgs().optString("path", "")
      val err = FileOpener.showInFolder(activity, path)
      if (err == null) {
        invoke.resolve(JSObject())
      } else {
        invoke.reject(err)
      }
    } catch (ex: Exception) {
      invoke.reject(ex.message ?: "showInFolder failed")
    }
  }

  /**
   * Embedded Tesseract (Arabic OCR) status: whether `ara`/`eng` language data
   * is on disk, and the directory TessBaseAPI is initialised with.
   */
  @Command
  fun tessStatus(invoke: Invoke) {
    ocrWorker.execute {
      val status = TessOcr.status(activity)
      val res = JSObject()
      res.put("ready", status.ready)
      res.put("dataPath", status.dataPath)
      res.put("languages", "ara+eng")
      status.error?.let { res.put("error", it) }
      invoke.resolve(res)
    }
  }

  /**
   * Downloads the Tesseract language data without reading anything: Settings'
   * install button (`download_ocr_language`), so a user can prepare the engine
   * before the first Arabic image instead of during a scan.
   */
  @Command
  fun tessPrepare(invoke: Invoke) {
    ocrWorker.execute {
      val error = TessOcr.ensure(activity)
      if (error != null) {
        invoke.reject(error)
        return@execute
      }
      val res = JSObject()
      res.put("dataPath", TessOcr.root(activity).absolutePath)
      invoke.resolve(res)
    }
  }

  /**
   * Reads one image with the embedded Tesseract, downloading the language data
   * on first use (ara ≈ 1.4 MB, eng ≈ 1.9 MB). Runs on a worker thread: the
   * Rust indexer waits on the answer, and the UI must not.
   */
  @Command
  fun tessOcr(invoke: Invoke) {
    val path = invoke.getArgs().optString("path", "")
    ocrWorker.execute {
      val downloadError = TessOcr.ensure(activity)
      if (downloadError != null) {
        invoke.reject(downloadError)
        return@execute
      }
      try {
        val res = JSObject()
        res.put("text", TessOcr.read(activity, path))
        invoke.resolve(res)
      } catch (ex: Exception) {
        invoke.reject(ex.message ?: "OCR failed")
      }
    }
  }

  /** Matches the window background and system-bar icons to the app theme. */
  @Command
  fun setTheme(invoke: Invoke) {
    val dark = invoke.getArgs().optString("theme", "dark") != "light"
    val target = activity as? ComponentActivity
    if (target == null) {
      invoke.reject("no activity")
      return
    }
    target.runOnUiThread {
      AppTheme.set(target, dark)
      invoke.resolve(JSObject())
    }
  }
}
