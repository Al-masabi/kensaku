// Kensaku — Android file-based folder picker (phone-test bug 4).
//
// ACTION_OPEN_DOCUMENT_TREE hides the shared-storage ROOT and the Download
// folder on most devices (DocumentsUI only exposes them through its drawer
// "internal storage" toggle). This screen lists real directories straight
// from java.io.File — possible because the setup flow grants
// MANAGE_EXTERNAL_STORAGE (or legacy READ_EXTERNAL_STORAGE below API 30) —
// and returns a plain filesystem path. content:// URIs never leave it.

package com.gochi.kensaku.mob

import android.app.Activity
import android.content.Intent
import android.graphics.Typeface
import android.os.Bundle
import android.os.Environment
import android.text.TextUtils
import android.widget.AdapterView
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView
import java.io.File

class FolderPickerActivity : Activity() {

  private class Row(val label: String, val dir: File?)

  private lateinit var current: File
  private lateinit var pathLabel: TextView
  private lateinit var list: ListView
  private lateinit var title: String
  private lateinit var useLabel: String
  private lateinit var cancelLabel: String
  private var rows: List<Row> = emptyList()

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    val root = Environment.getExternalStorageDirectory()
    current = File(intent.getStringExtra("startPath") ?: root.absolutePath)
    if (!current.isDirectory) current = root
    title = intent.getStringExtra("title") ?: "Select folder"
    useLabel = intent.getStringExtra("useButton") ?: "Use this folder"
    cancelLabel = intent.getStringExtra("cancelButton") ?: "Cancel"

    val density = resources.displayMetrics.density
    fun dp(v: Int): Int = (v * density + 0.5f).toInt()

    val rootLayout = LinearLayout(this)
    rootLayout.orientation = LinearLayout.VERTICAL
    rootLayout.setPadding(dp(16), dp(16), dp(16), dp(16))

    val titleView = TextView(this)
    titleView.text = title
    titleView.textSize = 18f
    titleView.typeface = Typeface.DEFAULT_BOLD
    rootLayout.addView(titleView)

    pathLabel = TextView(this)
    pathLabel.textSize = 12f
    pathLabel.setPadding(0, dp(4), 0, dp(8))
    pathLabel.ellipsize = TextUtils.TruncateAt.MIDDLE
    pathLabel.setSingleLine(true)
    rootLayout.addView(pathLabel)

    // Quick jumps to the two places the SAF tree picker cannot reach.
    val chips = LinearLayout(this)
    chips.orientation = LinearLayout.HORIZONTAL
    val chipRoot = Button(this)
    chipRoot.text = "Internal storage"
    chipRoot.textSize = 11f
    chipRoot.isAllCaps = false
    chipRoot.setOnClickListener { navigateTo(root) }
    val chipDownload = Button(this)
    chipDownload.text = "Download"
    chipDownload.textSize = 11f
    chipDownload.isAllCaps = false
    chipDownload.setOnClickListener { navigateTo(File(root, "Download")) }
    chips.addView(chipRoot, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
    chips.addView(
      chipDownload,
      LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f),
    )
    rootLayout.addView(chips)

    list = ListView(this)
    list.adapter = ArrayAdapter(this, android.R.layout.simple_list_item_1, mutableListOf<String>())
    list.onItemClickListener =
      AdapterView.OnItemClickListener { _, _, position, _ ->
        rows.getOrNull(position)?.dir?.let { navigateTo(it) }
      }
    rootLayout.addView(
      list,
      LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f),
    )

    val buttons = LinearLayout(this)
    buttons.orientation = LinearLayout.HORIZONTAL
    buttons.setPadding(0, dp(8), 0, 0)
    val cancel = Button(this)
    cancel.text = cancelLabel
    cancel.setOnClickListener {
      setResult(Activity.RESULT_CANCELED)
      finish()
    }
    val use = Button(this)
    use.text = useLabel
    use.setOnClickListener {
      val data = Intent()
      data.putExtra("path", current.absolutePath)
      setResult(Activity.RESULT_OK, data)
      finish()
    }
    buttons.addView(cancel, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
    buttons.addView(use, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
    rootLayout.addView(buttons)

    setContentView(rootLayout)
    navigateTo(current)
  }

  private fun navigateTo(dir: File) {
    val target = dir.absoluteFile
    if (!target.isDirectory) return
    current = target
    pathLabel.text = target.absolutePath
    val next = mutableListOf<Row>()
    val parent = target.parentFile
    if (parent != null && parent.isDirectory) next.add(Row("..", parent))
    val dirs = target.listFiles { f -> f.isDirectory }?.sortedBy { it.name.lowercase() }
    if (dirs == null || dirs.isEmpty()) {
      next.add(Row("(empty)", null))
    } else {
      for (d in dirs) next.add(Row(d.name, d))
    }
    rows = next
    @Suppress("UNCHECKED_CAST")
    val adapter = list.adapter as ArrayAdapter<String>
    adapter.clear()
    adapter.addAll(rows.map { it.label })
    adapter.notifyDataSetChanged()
  }
}
