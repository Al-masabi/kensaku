// Kensaku — embedded Tesseract for Arabic OCR on Android (ANDROID_PLAN.md §5
// "Phase 4 progress").
//
// The pre-Phase-4 bake-off picked Tesseract (ara+eng) over PP-OCRv5 by the
// numbers (mean CER 0.16 vs 0.40, 6x faster, half the size), and Android has no
// `tesseract` binary to shell out to, so the library ships inside the APK via
// JitPack (cz.adaptech.tesseract4android, Tesseract 5.5.1 + Leptonica 1.85).
//
// The Rust core reaches this class through the `kensaku-mob` plugin:
//   * `tessStatus` — is the language data on disk, where does it live;
//   * `tessOcr`    — read one image, downloading `ara`/`eng` on first use.
//
// Language data: `tessdata_fast` from the official tesseract-ocr repository
// (ara ≈ 1.4 MB, eng ≈ 1.9 MB), stored under the app's private files dir as
// `<filesDir>/tesseract/tessdata/<lang>.traineddata` — the layout TessBaseAPI
// requires, and a place API 29+ allows it to read.

package com.gochi.kensaku.mob

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import com.googlecode.tesseract.android.TessBaseAPI
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.max

object TessOcr {
  /** Languages used for indexing: Arabic plus English for mixed documents. */
  private const val LANGUAGES = "ara+eng"
  private val FILES = listOf("ara.traineddata", "eng.traineddata")

  /** Official `tessdata_fast` files (same models the desktop Tesseract uses). */
  private const val SOURCE = "https://github.com/tesseract-ocr/tessdata_fast/raw/main/"

  /** A traineddata cut short by a dropped connection is worse than none. */
  private const val MIN_BYTES = 200_000L

  /**
   * Long side handed to Tesseract.
   *
   * A 12 MP phone photo is 4000 px across, far past what recognition uses and
   * 48 MB of heap. The number is measured, not guessed: three photos taken with
   * the camera this app runs on (a booklet held in the hand, a monitor, a shelf)
   * were read at every long side from 1400 to 3000 px with the shipped
   * `tessdata_fast` models. 2000 px is the best of them and the fastest:
   *
   *   booklet  2 of 11 searchable words at 3000 px -> 9 at 2000 px, 3.0 s -> 2.1 s
   *   page     10 of 13 at 3000 px -> 12 at 2000 px, 0.6 s -> 0.3 s
   *   monitor  2 of 7 either way, 7.0 s -> 3.6 s
   *
   * Shrinking further is not free: the page photo reads nothing at 1400 px.
   */
  private const val MAX_LONG_SIDE = 2000

  /**
   * How many Tesseract engines may recognize at the same time.
   *
   * The Rust indexer extracts several files in parallel, so one synchronized
   * engine made OCR the slowest serial stage of a scan ("reading inside
   * documents" at a crawl on a phone). Each `TessBaseAPI` is not thread-safe,
   * but separate instances are: this is a small pool, not a lock. Two is a
   * memory decision, not a CPU one — every engine holds ~30 MB of native
   * model state, and the phone also has the WebView and ONNX Runtime loaded.
   */
  private const val MAX_ENGINES = 2

  /** Idle engines, ready to reuse. Guarded by [poolLock]. */
  private val pool = ArrayDeque<TessBaseAPI>()
  private val poolLock = Any()

  /** Bounds the number of simultaneous engines; one permit is one engine. */
  private val permits = java.util.concurrent.Semaphore(MAX_ENGINES, true)

  /** How many engines may exist at once; the plugin sizes its workers with it. */
  fun maxEngines(): Int = MAX_ENGINES

  /** Engines built so far and images read, for the log line. */
  private var created = 0
  private var reads = 0

  class Status(val ready: Boolean, val dataPath: String, val error: String?)

  /** `<filesDir>/tesseract`, the directory TessBaseAPI is initialised with. */
  fun root(context: Context): File = File(context.filesDir, "tesseract")

  fun tessdata(context: Context): File = File(root(context), "tessdata")

  /** What is on disk right now. Never downloads. */
  fun status(context: Context): Status {
    val dir = tessdata(context)
    val missing = FILES.filter { !File(dir, it).isFile() || File(dir, it).length() < MIN_BYTES }
    val error = if (missing.isEmpty()) null else "language data missing: ${missing.joinToString(", ")}"
    return Status(missing.isEmpty(), root(context).absolutePath, error)
  }

  /**
   * Puts whatever is missing in place. Returns an error message, or null.
   *
   * The APK ships `assets/tessdata/{ara,eng}.traineddata` (tools/android-prepare.mjs
   * fetches them at build time), so the first Arabic image works with no
   * network. The download is the fallback for a build that could not bundle
   * them, and for languages added later.
   */
  fun ensure(context: Context): String? {
    val dir = tessdata(context)
    if (!dir.isDirectory && !dir.mkdirs()) return "cannot create ${dir.absolutePath}"
    for (name in FILES) {
      val target = File(dir, name)
      if (target.isFile() && target.length() >= MIN_BYTES) continue
      if (copyBundled(context, name, target)) continue
      try {
        download(SOURCE + name, target)
      } catch (e: Exception) {
        return "download failed for $name: ${e.message}"
      }
    }
    return null
  }

  /** Copies the language file bundled in the APK. False when there is none. */
  private fun copyBundled(context: Context, name: String, target: File): Boolean {
    val part = File(target.parentFile, "${target.name}.part")
    return try {
      context.assets.open("tessdata/$name").use { input ->
        part.outputStream().use { output -> input.copyTo(output, 64 * 1024) }
      }
      val usable = part.length() >= MIN_BYTES && part.renameTo(target)
      if (!usable) part.delete()
      if (usable) {
        android.util.Log.i("KensakuOcr", "copied bundled $name (${target.length()} bytes)")
      }
      usable
    } catch (e: java.io.IOException) {
      // Not bundled in this build: the download below covers it.
      part.delete()
      false
    }
  }

  private fun download(url: String, target: File) {
    val connection = (URL(url).openConnection() as HttpURLConnection).apply {
      connectTimeout = 20_000
      readTimeout = 60_000
      instanceFollowRedirects = true
      setRequestProperty("Accept", "application/octet-stream")
    }
    try {
      val code = connection.responseCode
      if (code != HttpURLConnection.HTTP_OK) throw IllegalStateException("HTTP $code")
      // Write beside the target and rename, so an interrupted download never
      // leaves a truncated file that looks usable.
      val part = File(target.parentFile, "${target.name}.part")
      connection.inputStream.use { input ->
        part.outputStream().use { output -> input.copyTo(output, 64 * 1024) }
      }
      if (part.length() < MIN_BYTES) {
        part.delete()
        throw IllegalStateException("only ${part.length()} bytes")
      }
      if (!part.renameTo(target)) {
        part.delete()
        throw IllegalStateException("cannot move into place")
      }
      android.util.Log.i("KensakuOcr", "downloaded ${target.name} (${target.length()} bytes)")
    } finally {
      connection.disconnect()
    }
  }

  /**
   * Reads one image on a borrowed engine.
   *
   * Speed, and why this is not `@Synchronized` any more: a scan of a few
   * thousand photos spent its time here, and two things were wrong. Every call
   * built a `TessBaseAPI`, ran `init()` — which loads `ara` and `eng` from disk
   * and builds the recogniser state — and then threw it away, so the model was
   * paid for once per image; and one lock plus one worker thread meant a phone
   * with eight cores recognized one image at a time. Now the engines are built
   * once and borrowed from [pool], up to [MAX_ENGINES] in flight.
   *
   * `PSM_SINGLE_BLOCK` (6) stays: at [MAX_LONG_SIDE] `PSM_SPARSE_TEXT` (11)
   * finds one more word on a booklet (10 of 11 against 9) but collapses on a
   * page that fills part of the frame (6 of 13 against 12), and a photographed
   * page is the common case. Measured, not inherited from a default.
   *
   * The image is decoded here rather than handed over as a file, because a
   * phone photo stores the pixels the way the sensor saw them and puts the
   * rotation in EXIF `Orientation`; Tesseract reads pixels and ignores the tag,
   * so an upright page would be recognised sideways (see
   * `ci/android/fixtures/arabic-rotated-photo.jpg`).
   */
  fun read(context: Context, path: String): String {
    val file = File(path)
    if (!file.isFile) throw IllegalStateException("no such image: $path")
    // Waiting for an engine before decoding keeps peak memory at MAX_ENGINES
    // bitmaps instead of one per queued caller.
    permits.acquire()
    val engine = try {
      borrow(context)
    } catch (e: Throwable) {
      permits.release()
      throw e
    }
    // Every path returns the engine to the pool: rebuilding one is the cost
    // this method exists to stop paying.
    try {
      val page = loadUpright(file)
      try {
        engine.setImage(page)
        val text = engine.getUTF8Text() ?: ""
        countRead()
        return text
      } finally {
        page.recycle()
      }
    } finally {
      handOver(engine)
      permits.release()
    }
  }

  /** An idle engine, or a new one when the pool is empty. */
  private fun borrow(context: Context): TessBaseAPI =
    synchronized(poolLock) { pool.removeFirstOrNull() } ?: newEngine(context)

  /** Returns an engine to the pool. Never recycled: that costs the model load. */
  private fun handOver(engine: TessBaseAPI) {
    synchronized(poolLock) { pool.addLast(engine) }
  }

  private fun countRead() {
    val progress = synchronized(poolLock) {
      reads += 1
      if (reads % 50 == 0) "read $reads image(s) on $created engine(s) of at most $MAX_ENGINES" else null
    }
    if (progress != null) android.util.Log.i("KensakuOcr", progress)
  }

  /** Builds an engine and keeps it for the next image. */
  private fun newEngine(context: Context): TessBaseAPI {
    val tess = TessBaseAPI()
    if (!tess.init(root(context).absolutePath, LANGUAGES)) {
      tess.recycle()
      throw IllegalStateException("Tesseract init failed for $LANGUAGES in ${root(context)}")
    }
    tess.setPageSegMode(TessBaseAPI.PageSegMode.PSM_SINGLE_BLOCK)
    synchronized(poolLock) {
      created += 1
      val n = created
      android.util.Log.i("KensakuOcr", "tesseract engine #$n ready (at most $MAX_ENGINES)")
    }
    return tess
  }

  /** Decodes the image upright and no larger than [MAX_LONG_SIDE]. */
  private fun loadUpright(file: File): Bitmap {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.absolutePath, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
      throw IllegalStateException("cannot read the image: ${file.absolutePath}")
    }
    val options = BitmapFactory.Options().apply {
      inSampleSize = sampleSizeFor(bounds.outWidth, bounds.outHeight)
    }
    val decoded = BitmapFactory.decodeFile(file.absolutePath, options)
      ?: throw IllegalStateException("cannot decode the image: ${file.absolutePath}")

    var page = applyOrientation(decoded, orientationOf(file))
    if (page !== decoded) decoded.recycle()

    val longSide = max(page.width, page.height)
    if (longSide > MAX_LONG_SIDE) {
      val scale = MAX_LONG_SIDE.toFloat() / longSide
      val smaller = Bitmap.createScaledBitmap(
        page,
        max(1, (page.width * scale).toInt()),
        max(1, (page.height * scale).toInt()),
        true,
      )
      if (smaller !== page) page.recycle()
      page = smaller
    }
    return page
  }

  /**
   * Power-of-two subsampling that still leaves at least [MAX_LONG_SIDE] pixels
   * on the long side, so the final resize downscales instead of upscaling.
   */
  private fun sampleSizeFor(width: Int, height: Int): Int {
    var sample = 1
    while (max(width, height) / (sample * 2) >= MAX_LONG_SIDE) sample *= 2
    return sample
  }

  /** EXIF orientation of a file, or [ExifInterface.ORIENTATION_NORMAL]. */
  private fun orientationOf(file: File): Int =
    try {
      ExifInterface(file.absolutePath)
        .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
    } catch (e: Exception) {
      // PNG/WebP, no metadata, or an unreadable header: the pixels as stored.
      ExifInterface.ORIENTATION_NORMAL
    }

  /** Applies EXIF orientation, so recognition sees the page the way a viewer does. */
  private fun applyOrientation(bitmap: Bitmap, orientation: Int): Bitmap {
    val matrix = Matrix()
    when (orientation) {
      ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
      ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
      ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
      ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
      ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
      ExifInterface.ORIENTATION_TRANSPOSE -> {
        matrix.postRotate(90f)
        matrix.postScale(-1f, 1f)
      }
      ExifInterface.ORIENTATION_TRANSVERSE -> {
        matrix.postRotate(270f)
        matrix.postScale(-1f, 1f)
      }
      else -> return bitmap
    }
    return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
  }
}
