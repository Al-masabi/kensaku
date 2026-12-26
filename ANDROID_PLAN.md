# Kensaku for Android — Porting Plan

> Status: **draft, waiting for approval.** No implementation starts before this
> plan is approved. This document is the contract for the port: every desktop
> feature gets a verdict — **Port as-is**, **Adapt (how)**, or **Impossible on
> Android (why)** — and any feature not in this table is out of scope.

## 0. ملخص تنفيذي (Arabic executive summary)

الهدف: نقل تطبيق Kensaku إلى أندرويد مع الحفاظ على الميزات، باستخدام دعم
Tauri 2 للجوال وإعادة استخدام الكود الحالي (لا إعادة كتابة). أهم القرارات:

- **البحث والفهرسة ومستخرجات الملفات** (PDF، Office، EPUB، ODF، RTF، البريد،
  النصوص والأكواد) تنتقل كما هي — كود Rust خالص.
- **OCR يعمل بالكامل على الجهاز**: ONNX Runtime مدمج (arm64) مع PP-OCRv6
  للنص اللاتيني، و**Tesseract4Android مدمج للعربية** (`ara+eng`، بيانات اللغة
  داخل الـAPK) — اختير بقياس: متوسط خطأ 0.16 مقابل 0.40 لـPP-OCRv5.
- **واجهة باللمس** للهواتف (ليست نافذة سطح مكتب مصغّرة)، مع دعم **RTL** للعربية،
  وبحث عربي، وOCR عربي.
- **إذن التخزين**: نافذة أول تشغيل تطلب «الوصول لجميع الملفات» (مناسب
  لتثبيت APK خارج Google Play) مع بديل SAF.
- **البديل عن صينية النظام والاختصار العام**: بلاط إعدادات سريعة (Quick
  Settings Tile)، وأداة شاشة رئيسية (Widget)، واختصارات التطبيق.
- **MCP/HTTP محلي** على جهاز واحد فقط، **معطّل افتراضيًا**.
- **البناء السطحي (desktop) يبقى يعمل**، والتراخيص MIT تبقى كما هي.
- العمل يتم على فرع الجلسة `arena/bc53db66-kensaku` (Arena يثبّت اسم الفرع
  لهذه الجلسة — لا يمكن تسميته `android`؛ يُمنع الدفع إلى `master`).
- كل مرحلة تنتهي ببناء ناجح لـ **debug APK (arm64)** في GitHub Actions
  + التزام (commit) + **تقرير بالعربية** ينتهي بقائمة «ما يجب تجربته على
  هاتفك». لا ميزات وهمية؛ أي شيء غير مُختبر يُصرَّح به بوضوح.

### التعديلات المعتمدة (مراجعة المستخدم — تُدمج في الجداول أدناه)

1. **الأداة (Widget):** واجهات أندرويد لا تقبل نصًا مكتوبًا داخل الأداة —
   therefore the widget is a **search-bar-shaped button** that opens the app
   with the search field focused and the keyboard up (no query typing in the
   widget itself).
2. **بلاط Quick Settings:** بلاطان منفصلان — «فتح البحث» و«إيقاف/استئناف
   الفهرسة» — بلا conf依赖 على «الإجراء الثانوي» (deprecated على أندرويد حديث).
3. **التوقيع:** مفتاح debug واحد ثابت لكل بناءات CI (يُرتكَز في المستودع)،
   حتى يمكن تثبيت كل APK جديد فوق القديم **بدون فقدان الفهرس**.
4. **CI:** كلا المصنفَّين `android.yml` و`ci.yml` يعملان فعليًا على فرع
   الجلسة (إضافة فرع الجلسة إلى مُشغِّلات `ci.yml`).
5. **البحث بالمعنى بالعربية:** النموذج الحالي `potion-base-8M` **إنجليزي
   فقط** — المقترح: `minishlab/potion-multilingual-128M` (انظر §2.11).
6. **OCR العربي:** اختبار مبكر لنماذج PP-OCR العربية على صور عينة (بما فيها
   ترتيب النص من اليمين لليسار)؛ Tesseract ليس مستحيلًا — بديل احتياطي
   **Tesseract4Android** (مكتوب مضمّن) إذا كانت الجودة رديئة.
7. **تقرير كل مرحلة** ينتهي بقائمة دقيقة لما يجب تجربته على الهاتف.

## 1. Approach (how the port works)

The desktop app is a Tauri 2 shell over a pure-Rust core (`kensaku_lib`):
walker → extractors → SQLite metadata + in-memory arena + Tantivy + static
embedding tables. **None of the search/index logic lives in the webview**, so
the Android port reuses it wholesale. Only the shell and the OS integration
change.

| Layer | Desktop today | Android plan |
|---|---|---|
| Core (`indexer/`, `search/`, `query/`, `embed/`, `ocr/`, `ocr_indra/`, `preview/`, `agent/`) | Rust, OS-agnostic except noted below | **Reused as-is** behind `cfg(desktop)`/`cfg(mobile)` gates for the few OS-specific spots |
| Shell | Tauri 2 desktop window + tray + global shortcut | Tauri 2 mobile (`src-tauri/gen/android`, generated at build time by `tools/android-prepare.mjs` from the CLI template pinned in `bun.lock` + a committed customization layer `ci/android/overlay/`), single-Activity, edge-to-edge, touch-first |
| Storage access | Full filesystem | `MANAGE_EXTERNAL_STORAGE` ("All files access") requested in the setup flow — legitimate for a sideloaded APK, not for Play; SAF tree picker as the fallback and for narrow scopes |
| Background work | In-process indexer + optional `kensaku-daemon` | In-app foreground service during scans + WorkManager periodic reconcile (battery-aware) |
| OCR runtime | `ort` `load-dynamic` + system `libonnxruntime`, Tesseract fallback | `ort` `load-dynamic` with **bundled `libonnxruntime.so` (arm64) in `jniLibs`**, PP-OCRv6/Indra/Arabic packs downloaded on demand; Tesseract-as-a-binary is gone, with **Tesseract4Android (embedded library) as the contingency** if the Arabic spike (Phase 1b) shows poor PP-OCR quality (see table) |
| Desktop conveniences | Tray, hotkey, autostart, updater, CLI/MCP/daemon | Replaced or gated (see table); Quick Settings tile + widget + app shortcuts instead of tray/hotkey |
| Custom native code | NSIS hooks, Info.plist, manifest | A small Kotlin layer in the committed `ci/android/overlay/` (copied into `gen/android` by `tools/android-prepare.mjs` at build time): permission flow, TileServices, AppWidget, shortcuts, battery status, install-unknown-apps update flow |

Key technical bets (each verified before the phase that depends on it is
declared done):

1. **The Rust core cross-compiles to `aarch64-linux-android`.** Everything in
   `Cargo.toml` is pure Rust except `ort` (dynamic), `windows` (already
   Windows-gated), and `libc`/`fs4`/`notify` (Unix-friendly). `rusqlite`
   bundles SQLite and compiles with the NDK. `msg_parser`, `lopdf`, `zip`,
   `quick-xml`, `tree-sitter-*`, `tantivy`, `nucleo-matcher`, `jwalk`,
   `paddleocr_rs_onnx` (vendored) are Rust code — Android is just another
   Linux target.
2. **ONNX Runtime ships as `libonnxruntime.so` in the APK.** `ort`'s
   `load-dynamic` dlopens it from the app's native library dir. This is the
   same mechanism the desktop build uses (it already tolerates a missing
   runtime by falling back). If dynamic loading fails on a device, OCR
   degrades gracefully exactly like desktop does today — never crashes.
3. **Tauri 2 mobile plugins** give us the dialog (SAF) picker, opener
   (Intent-based open), and process APIs on Android; the desktop-only plugins
   (`global-shortcut`, tray) compile out with target gates.

## 2. Feature table — every desktop feature

Legend: ✅ **Port as-is** · 🔧 **Adapt** (how) · ⛔ **Impossible on Android** (why) · ➕ **Android-only addition**.

### 2.1 Search and ranking

| # | Feature (desktop today) | Verdict | Detail |
|---|---|---|---|
| 1 | Fuzzy filename search (nucleo-matcher, char-bloom prefilter, top-k) | ✅ Port as-is | Pure Rust |
| 2 | BM25 content search (Tantivy, schema v4) | ✅ Port as-is | Pure Rust; same schema, same folds |
| 3 | Meaning/semantic search (static i8 embedding table, 240-token units, model_id tracking) | ✅ Port as-is | Table lookup + weighted mean; no GPU needed. Model files (~7.3 MiB table + tokenizer) download in setup, as on desktop |
| 4 | Folded/substring fallback (trigram + look-alike normalization `0/o`, `m/rn`, …) | ✅ Port as-is | Pure Rust |
| 5 | Typo-tolerant matching | ✅ Port as-is | Same tiers (this is the goal: name + content + meaning + typo) |
| 6 | Rank fusion: RRF, exact/prefix name bonus, smooth recency, frecency, depth penalty, deterministic tie-break | ✅ Port as-is | Pure Rust |
| 7 | Highlighted snippets (`get_snippets`) | ✅ Port as-is | Pure Rust |
| 8 | Facet counts (categories, lang/size/time) over the full matched set | ✅ Port as-is | Computed in the core |
| 9 | Exhaustive mode + agent cursors (`k1-`/`k2-`, `cursor_limit_reached`) | ✅ Port as-is | Pure Rust |
| 10 | Version groups and near-identical screenshot bursts (dHash + OCR line overlap) | ✅ Port as-is | Pure Rust (visual pack optional, see #37) |
| 11 | Optional "smart" ONNX embedding model (`smart-embeddings`) | 🔧 Adapt | Same `ort` dynamic-loading path as OCR; bundled `libonnxruntime.so` makes it work on device. Ship behind the same opt-in flag |

### 2.2 Query language, natural language, filters, sorting

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 12 | Query grammar: `type:` `ext:` `in:` `path:` `modified:` `size:` `is:` `lang:` `name:` `content:` `re:` `mode:exhaustive`, quotes, `near[n]`, `-negation`, unknown-key-is-literal, parse hints | ✅ Port as-is | `query/` is pure Rust |
| 13 | Natural-language dates: `today`, `yesterday`, `last week/month/year`, weekday names, `N days ago` | 🔧 Adapt | Core logic reused as-is (deterministic rules, chips). Arabic phrases are added in Phase 8 (`query/intent.rs` keyword tables get an Arabic set: «اليوم»، «أمس»، «الأسبوع الماضي»، …) |
| 14 | Size/quality words (`big`, `tiny`, `under 5 MB`, `latest`, `biggest`, …) | 🔧 Adapt | Same as #13 — English as-is; Arabic vocabulary added in Phase 8 |
| 15 | Aliases (Settings → Search → Aliases, OR-expansion chip) | ✅ Port as-is | Pure Rust + settings UI |
| 16 | Interpretation chips (every inference removable) | ✅ Port as-is | Frontend logic reused |
| 17 | Scope `@` folder picker (folded trie, exact > prefix > fuzzy) | 🔧 Adapt | Core trie as-is; the picker UI becomes a bottom sheet listing indexed roots + subfolders (touch-friendly) |
| 18 | `/` command menu (`/images /pdf /docs /code /media /recent /errors /diagrams /dupes /reindex /doctor /settings`) | 🔧 Adapt | Same commands; menu becomes a touch bottom sheet with large rows |
| 19 | Sorting: Best match, Newest, Oldest, Largest, Name (server-side before limit) | ✅ Port as-is | Pure Rust |
| 20 | Filter semantics (OR within category row, AND against text; include/exclude) | 🔧 Adapt | Semantics as-is; **Alt-click → exclude** becomes a long-press / toggle button pair on touch (Alt-click remains for external keyboards) |
| 21 | Load more / ranked pagination | 🔧 Adapt | As-is logic; infinite-scroll trigger on touch |
| 22 | Query history, recent queries, `remember_query` | ✅ Port as-is | Pure Rust + UI |

### 2.3 File formats and extraction

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 23 | PDF text (lopdf), incl. per-page timeout policy | ✅ Port as-is | Pure Rust |
| 24 | Scanned PDFs → OCR page-by-page (`pdf_image`) | 🔧 Adapt | Same code; runs on the bundled ONNX runtime (see OCR section) |
| 25 | Office: DOCX / PPTX / XLSX (zip + quick-xml) | ✅ Port as-is | Pure Rust |
| 26 | EPUB and ODF (ODT) | ✅ Port as-is | Pure Rust — this covers the "ODF" requirement (ODT is the ODF text format indexed today) |
| 27 | RTF | ✅ Port as-is | Pure Rust |
| 28 | Email: `.eml` (mail-parser) and `.msg` (msg_parser/OLE) | ✅ Port as-is | Pure Rust; compile-verified on the NDK target in Phase 3 |
| 29 | Parquet (snap/flate2/zstd/lz4 backends) | ✅ Port as-is | Pure Rust |
| 30 | Delimited (CSV/TSV), Markdown | ✅ Port as-is | Pure Rust |
| 31 | Text and code: 50+ extensions (rs/ts/tsx/js/jsx/py/go/json/sh/log/sql/…), tree-sitter symbols | ✅ Port as-is | Pure Rust C parsers via tree-sitter crates |
| 32 | External extractor plugins (user-configured executables) | ⛔ Impossible | Android apps cannot spawn arbitrary helper executables; the config stays parsed but the section is hidden on Android with a note |
| 33 | Content policy: 100 MB file cap, 4 MB text cap, 48 semantic units, per-file timeout, 3 retries, "pending" semantics | 🔧 Adapt | Policy reused; memory budgets (`util/budget.rs`) get lower mobile defaults (decode 192 MB, parse 128 MB) with the same env overrides |

### 2.4 OCR (fully on-device — required)

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 34 | PP-OCRv6 tiny (det+rec+dict) via vendored `paddleocr_rs_onnx` + `ort` | 🔧 Adapt | Ships inside the APK: `libonnxruntime.so` (arm64) in `jniLibs`, `ort` `load-dynamic` loads it; model packs (~15 MB) download once in setup, exactly like desktop. On-device, offline afterwards |
| 35 | Indra engine (higher-quality pack, ~27 MB, `rec` + `rec_cjk`) | 🔧 Adapt | Same mechanism as #34; downloadable pack |
| 36 | Tesseract fallback + `eng.traineddata` picker | 🔧 Adapt | The Tesseract **binary** is gone from Android; Tesseract **as a library** is how a phone reads Arabic. **Tesseract4Android 4.9.0** (`cz.adaptech.tesseract4android`, Tesseract 5.5.1 + Leptonica 1.85, JitPack) is a Gradle dependency of the overlay app and is reached from Rust through the `kensaku-mob` plugin (`TessOcr.kt`: `tessStatus` / `tessPrepare` / `tessOcr`), so `tesseract_ocr()` in the image extractor calls it instead of spawning a program. Language data (`ara` + `eng` from `tessdata_fast`, ~3.3 MB) is bundled as APK assets by `tools/android-prepare.mjs` and copied to `<filesDir>/tesseract/tessdata` on first use — the phone works offline; a runtime download only covers a build without the assets. Desktop keeps the system binary |
| 37 | OCR image preprocessing (deskew, order, imageops in `ocr_indra/`) | ✅ Port as-is | Pure Rust |
| 38 | OCR for screenshots & images indexed into content (toggle + re-scan on change) | ✅ Port as-is | Pure Rust orchestration |
| 39 | **Arabic OCR** (new) | 🔧 Adapt | **Decided 2026-12-22 by the bake-off** (§5 «Pre-Phase-4 engine bake-off»): Arabic = **Tesseract `ara+eng`**, mean CER **0.16** against PP-OCRv5's **0.40**, 226 vs 1322 ms/MP, both correct on RTL order. On Android that engine is the embedded library in row 36, and it is the default OCR engine of a fresh Android install (`default_ocr_engine`); the Settings/Setup engine choice offers it again on phones. The PP-OCRv5 Arabic recognizer ships no pack: it stays available only through the Latin path it already serves (inline Latin skipped, Arabic-Indic digits partial, heavy-noise scans weak). The verdict rests on 7 synthetic fixtures — **real phone photos are still unmeasured** |
| 40 | Screenshot-burst comparison using OCR line overlap | ✅ Port as-is | Pure Rust |

### 2.5 Indexing, scanning, background work (battery limits — required)

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 41 | Incremental indexing (size+mtime skip), rename tracking `(device, inode)` | ✅ Port as-is | ext4/FUSE report inode/dev; `metadata.db` logic untouched |
| 42 | Walker (jwalk) + ignore presets + hidden skip + sensitive default-deny (`.ssh`, `.pem`, `.env*`, …) | ✅ Port as-is | Pure Rust |
| 43 | File watcher (notify/inotify) + idle delta merge | 🔧 Adapt | inotify works on Android; watch the granted roots only. Plus a WorkManager periodic stat-reconcile as a safety net (watchers are unreliable when Doze suspends the process) |
| 44 | Crawl modes `full` / `balanced` / `eco` with pacing | 🔧 Adapt | Modes reused; `util/power.rs` gets an Android implementation reading **BatteryManager** (via the Kotlin layer) instead of `/sys/class/power_supply`; eco mode also maps to WorkManager constraints (run heavy OCR/embedding only while charging when the user picks eco) |
| 45 | Battery-aware pacing (`should_pace`, extraction throttle) | 🔧 Adapt | As above — this is the "respects battery limits" requirement; verified in Phase 3 |
| 46 | Memory budgets (decode/parse/background semaphores) | 🔧 Adapt | Same code, lower defaults on mobile (#33) |
| 47 | Search-first startup; background stat reconcile after first full scan | 🔧 Adapt | Same flow; on Android the first scan runs in a **foreground service** ("Indexing…" notification) so Android does not kill it; subsequent reconciles are WorkManager jobs |
| 48 | Unavailable roots preserved (unplugged storage) | ✅ Port as-is | Same SQLite semantics; SAF trees that vanish behave like unmounted roots |
| 49 | "Names only" per folder (never read/OCR/embed below it) | ✅ Port as-is | Pure Rust |
| 50 | Cloud placeholder detection (OneDrive/iCloud sparse files) | ⛔ Impossible | Desktop-specific (Windows reparse points, APFS `SF_DATALESS`). Android SAF never exposes placeholder metadata; nothing to detect. The code stays compiled out on Android |
| 51 | Thumbnails (320 px JPEG cache) + dimensions cache | ✅ Port as-is | Pure Rust (`image` crate) |
| 52 | Pause indexing toggle | ✅ Port as-is | Reused; also surfaced on the Quick Settings tile (#89) |
| 53 | Rebuild / re-index (`/reindex`, `rebuild_index`) | ✅ Port as-is | Pure Rust |

### 2.6 UI — previews, views, themes, touch-first (required)

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 54 | Search-as-you-type results, ranked list | ✅ Port as-is | React frontend reused |
| 55 | Grid view and list view toggle | 🔧 Adapt | Both kept; default on phones = list (readable), grid available; both become touch-sized (48 px+ targets), switch persists |
| 56 | Light and dark themes | ✅ Port as-is | `useTheme` + CSS reused; respects Android system theme on first run |
| 57 | Preview (Space): PDFs, images, text/code | 🔧 Adapt | Content rendering reused (`preview_jpeg`, text preview); invocation becomes tap-to-open bottom-sheet preview + "Open with" (Android Intent via `tauri-plugin-opener`) for anything external. Space remains for hardware keyboards |
| 58 | File details dialog, hover details | 🔧 Adapt | Hover becomes tap → details sheet (hover does not exist on touch) |
| 59 | Home: pinned files, recents, saved searches, suggested queries | ✅ Port as-is | Same commands (`get_home_data`, `toggle_pin`, …); layout adapts to vertical scroll |
| 60 | Multi-select, copy/move files, context menu | 🔧 Adapt | Long-press to select, action bar for copy/move; same Rust commands (`copy_files`, `move_files`) |
| 61 | Keyboard-first navigation (arrows, Enter to open, hotkeys) | 🔧 Adapt | Becomes **touch-first**: large targets, bottom sheets, swipe-to-dismiss, pull-to-refresh status. Keyboard shortcuts (Enter/Space/arrows/Alt-click) remain for hardware keyboards — not the primary path |
| 62 | **Touch-first phone UI (not a shrunken desktop window)** (requirement) | ➕ Adapt pass | Dedicated mobile layout pass: bottom nav (Home/Search/Settings), full-width search bar with mic-less input, chips row scrollable horizontally, FABs, safe-area insets, edge-to-edge, larger fonts, no hover-only affordances, no window chrome assumptions. This is a design pass over the same components, not a rewrite |
| 63 | Window mode picker (launcher vs desktop window), "keep running when closed", hide-to-tray | ⛔ Impossible | There are no windows/trays on Android. Settings hides these; the app is always a single full-screen Activity. The launcher-mode idea maps to "open straight into search" (search input auto-focused) — kept as a preference |
| 64 | Duplicates modal (`/dupes`) | ✅ Port as-is | Pure Rust + modal → full-screen sheet on phone |
| 65 | Help dialog + filter cheat sheet | 🔧 Adapt | Reused content; accessible from settings and an empty-search hint |
| 66 | Virtualized grid/rows (VirtualGrid) | 🔧 Adapt | Reused; tuned for touch scroll (momentum, larger overscan) |
| 67 | Sparkline / indexing banner / progress + ETA during scan | ✅ Port as-is | Reused; on Android the notification mirrors progress |
| 68 | i18n English / Simplified Chinese / Russian | ✅ Port as-is | i18next as-is; system-language detection works on Android |

### 2.7 Setup and settings

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 69 | Guided first-run setup (folders, exclusions, prefs, optional packs, first scan, Done) | 🔧 Adapt | Same steps + **storage permission step** (see §3): request "All files access" via the system settings intent (sideload-appropriate), fall back to SAF folder grants; setup explains why |
| 70 | **Storage permission flow** (requirement) | ➕ Adapt | See §3 |
| 71 | Folders: add/remove roots, drag-and-drop, Names-only switch | 🔧 Adapt | Drag-and-drop replaced by the **app-built folder picker** returning real paths (the dialog plugin cannot pick folders on Android — verified, see §3 Phase 2 note 3); Names-only kept |
| 72 | Exclusion presets (Developer / Creative / All-round), custom dirs + extensions | ✅ Port as-is | Pure Rust + UI |
| 73 | Search settings: thumbnails, layout, semantic toggle, OCR engine/language, crawl mode, pause, aliases, cheat sheet | 🔧 Adapt | As-is except OCR engine list (no Tesseract row) and crawl mode gains a battery hint |
| 74 | Meaning search settings: model status, f32 table switch, queue depth, Re-embed, model files | 🔧 Adapt | Reused; downloads shown in MB with mobile data warning |
| 75 | Agents settings: MCP config, one-click connect, HTTP token, CLI examples | 🔧 Adapt | See §2.8 — Android shows only the local HTTP toggle + token; CLI/connect sections hidden |
| 76 | Health: Doctor checks | 🔧 Adapt | Same checks minus inotify-limit/desktop-autostart rows (or adapted: inotify still relevant), plus Android-specific rows (permission state, battery optimization exemption status) |
| 77 | Stats for Nerds (p50/p95/p99, index composition, queue, RSS, model ids) | ✅ Port as-is | Pure Rust |
| 78 | About: version, update controls + release notes, report an issue, Reset everything | 🔧 Adapt | Version/reset/report as-is; update controls see #82 |
| 79 | Autostart / start at login + self-heal | ⛔ Impossible | Android has no login items. Replaced by: WorkManager background indexing after reboot (toggle, default off) and the tile/shortcut entry points. The autostart setting is hidden on Android |
| 80 | Config file (`config.json`), `KENSAKU_DATA_DIR`, portable marker | 🔧 Adapt | `config.json` + `KENSAKU_DATA_DIR` semantics kept (data dir = app-specific external dir, shown in About). Portable marker is meaningless on Android — hidden |
| 81 | Single-instance lock + `window.request` + `--toggle` | 🔧 Adapt | Android's `singleTask` launch mode + onNewIntent replaces it natively |
| 82 | Auto-update (signed releases via `tauri-plugin-updater`) | 🔧 Adapt | Keep the update **check** (same endpoint, informational). APK install uses the system package installer intent (`REQUEST_INSTALL_PACKAGES` permission, sideload-appropriate). Update flow is **opt-in** and marked *untested on real devices* until Phase 9 |

### 2.8 Agents: MCP / CLI / local HTTP (adapt where Android allows, off by default — required)

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 83 | `kensaku-cli` (`search`, `state`, `json` output) | ⛔ Impossible | No terminal, no way to install executables on the PATH. The local HTTP API (#85) exposes the same read-only search/state to tools on the same device (e.g. via ADB forward) |
| 84 | MCP over stdio (`kensaku-cli mcp`) | ⛔ Impossible | MCP stdio servers are child processes of a desktop client; a phone app cannot be spawned as a stdio process |
| 85 | Local HTTP/SSE MCP transport (`serve --port`, bearer token, `/mcp /health /search /events`) | 🔧 Adapt | Same `agent/http.rs` code, bound to **127.0.0.1 only**, started from a Settings toggle, **off by default** (requirement). Token in `http.token` as today. Reachable from a paired computer only through `adb forward`/`adb reverse` — documented. Never binds 0.0.0.0 |
| 86 | One-click connect (writes Claude/Cursor config) | ⛔ Impossible | Those desktop clients' config files don't exist on the phone. Hidden on Android |
| 87 | `kensaku-daemon` + JSON-RPC over UDS | ⛔ Impossible (and unnecessary) | Android has no second process model for this; the app process is the single index owner (same code path as Windows in-process mode) |
| 88 | Read-only agent guarantees (no file mutation via MCP) | ✅ Port as-is | Same read-only handlers |

### 2.9 Desktop shell items → Android replacements (required)

| # | Desktop feature | Verdict | Android replacement |
|---|---|---|---|
| 89 | System tray (Open Search / Quit) | ⛔ Impossible | **Two Quick Settings tiles** (➕): *Tile 1 — Open Kensaku* (tap = open search) and *Tile 2 — Pause/Resume indexing* (tap toggles the indexing pause). No "secondary action" is used (the secondary-tap API is deprecated on modern Android); long-press opens app settings, which is the platform default |
| 90 | Global hotkey (Alt+Space summon) | ⛔ Impossible | **Home-screen widget** (➕): a **search-bar-shaped button** (widgets cannot accept typed text — RemoteViews has no editable field), so tapping anywhere on it opens the app with the search field focused and the keyboard up. Plus the launcher app icon opening straight into search (auto-focus) |
| 91 | Launcher mode summon/toggle semantics | ⛔ Impossible | **App shortcuts** (➕): long-press app icon → "Search", "Re-index", "Duplicates", "Settings" (static + dynamic shortcuts) |
| 92 | Window chrome, resize, multiple modes | ⛔ Impossible | Full-screen single Activity with back-gesture semantics (back closes sheets first, then exits search to home view) |

### 2.10 Maintenance, diagnostics, licensing

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 93 | Doctor (`/doctor`, on-demand checks, doctor actions) | 🔧 Adapt | As #76 |
| 94 | Crash log (`crash.log`) | ✅ Port as-is | App-specific dir |
| 95 | Reset everything (with retry dance) | ✅ Port as-is | Pure Rust |
| 96 | Startup milestone log (`kensaku.log`) | ✅ Port as-is | Pure Rust |
| 97 | Update-check privacy posture (no telemetry, no cloud search) | ✅ Port as-is | Same: only pack/model downloads + optional update check leave the device |
| 98 | MIT license + original copyright notice (requirement) | ✅ Port as-is | `LICENSE` untouched ("Copyright © 2026 Yash Jangid" stays); `bundle.copyright` preserved; the About screen shows the same notice; new Kotlin code is added under the same MIT terms in the same repo |
| 99 | Desktop build keeps working (requirement) | ✅ Port as-is | All Android-specific code is `cfg`-gated or in `gen/android`; existing CI (`ci.yml`) stays green and keeps running on every PR; every phase must keep it green |

### 2.11 Arabic (requirement — RTL, Arabic search, Arabic OCR)

| # | Feature | Verdict | Detail |
|---|---|---|---|
| 100 | Arabic interface, RTL layout | 🔧 Adapt | New `ar` locale (all 10 namespaces like en/zh/ru); `dir="rtl"` driven by i18next language; CSS audit: Tailwind logical properties (`ms-`/`me-`/`ps-`/`pe-`), mirrored icons where needed, no hard-coded left/right in components (grep-enforced) |
| 101 | Arabic text search (documents + filenames) | 🔧 Adapt | Arabic is whitespace-delimited so the simple tokenizer already segments it, but quality needs: diacritic/tatweel stripping, alef/hamza/taa-marbuta normalization in the **folded** tier and a normalizing form for the exact tier (query and document side symmetric), plus Arabic-aware folding in `search/fuzzy.rs` name matching. Covered by unit tests with Arabic fixtures |
| 101b | **Arabic meaning search** (semantic) | 🔧 Adapt | **Finding:** the default model `minishlab/potion-base-8M` is distilled from `bge-base-en-v1.5` and trained on English only — Arabic (and all non-English) gets weak semantic signal today, on desktop too. **Proposal:** add `minishlab/potion-multilingual-128M` (MIT, released 2025-05) as an opt-in downloadable model: distilled from `BAAI/bge-m3` with TokenLearn on C4, **101 languages including Arabic**, **256-dim** output (same rank as the 256-dim base table's shape family), ~90.9% of LaBSE on mteb mean. **Sizes:** 128M params → f32 ≈ 512 MB, f16 ≈ 256 MB, **i8 ≈ 128 MB** — the existing i8-with-per-row-scales table format (`embed/table.rs`) loads it unchanged; same static recipe (tokenize → table lookup → mean → normalize), so **no ONNX runtime needed at query time**. It is fetched on demand (never in the default payload), behind the existing `model_id` separation so vector spaces never mix; f16 variant (256 MB) is the alternative if recall holds. Rejected alternatives: `intfloat/multilingual-e5-small` (118M-param transformer → needs the ONNX smart path, slower on phones, ~120 MB int8), `M2V_multilingual_output` (471M → far too big). The Phase 8 work wires the model into the pack system + a semantic-jump test in Arabic (e.g. سيارة ~ مركبة) |
| 102 | Arabic OCR | 🔧 Adapt | #39: downloadable on-device Arabic recognition pack (PP-OCR Arabic rec model + dict), selectable in Settings → Search → OCR language |
| 103 | Arabic natural-language dates/filters | 🔧 Adapt | #13/#14: Arabic keyword tables in `query/intent.rs` |
| 104 | Arabic month/weekday names in date chips display | 🔧 Adapt | Locale-formatted via i18next |

## 3. Android-only additions (detail)

1. **Storage permission flow** (setup step + settings status):
   - Primary: `MANAGE_EXTERNAL_STORAGE` — an intent to the system "All files
     access" screen, then verify with `Environment.isExternalStorageManager()`.
     Chosen because this APK is for **sideloading** (not Play), and desktop-parity
     indexing of shared storage needs it. The setup copy explains what is
     indexed and that nothing leaves the device.
   - Fallback: SAF tree picker (app-built Kotlin picker, `ACTION_OPEN_DOCUMENT_TREE`
     — the dialog plugin cannot pick folders on Android, see the Phase 2
     note below); tree URIs are mapped back to real filesystem paths where
     possible, otherwise rejected; degrade gracefully (a scoped setup indexes
     only usable trees and says so).
   - Media-only shortcut: `READ_MEDIA_IMAGES/AUDIO/VIDEO` path for users who
     want a lighter scope.
   - Re-check on resume; Doctor reports the effective scope.
2. **Quick Settings tiles** (two, no secondary actions): *Open Kensaku* and
   *Pause/Resume indexing*.
3. **Home-screen widget** — a search-bar-shaped **button** (Android widgets
   cannot accept typed text); tapping it opens the app with the search field
   focused and the keyboard raised.
4. **App shortcuts** — Search, Re-index, Duplicates, Settings.
5. **Foreground indexing service + WorkManager** — the battery-respecting
   background indexing story (§2.5).
6. **Battery API bridge** — Kotlin exposes charging state to `util/power.rs`.
7. **Local HTTP MCP** — §2.8, off by default.

### Phase 2 notes (recorded from the Phase 1 device test on a real phone)

1. **Safe-area insets:** the top buttons (theme + minimize row in the setup
   header) overlap the Android status bar — the webview draws edge-to-edge
   behind it. Phase 2 must apply `env(safe-area-inset-*)` (with
   `viewport-fit=cover` + the Android window-insets bridge) to the app shell,
   starting with the setup header.
2. **Desktop window chrome on Android:** the setup header shows a **minimize
   button** (`getCurrentWindow().minimize()` in `src/components/SetupModal.tsx`)
   and `WindowModePicker` draws desktop traffic-light dots. On Android these
   are meaningless — hide the minimize button and the desktop window-frame UI
   there (the "launcher vs app" choice maps to "open straight into search").
3. **tauri-plugin-dialog cannot pick folders on Android** (verified 2026-12
   against the official plugin docs: the Supported Platforms table says
   *"android — Does not support folder picker"*, and even single-file
   `open()` returns `content://` URIs, never filesystem paths). The Rust
   indexer walks real paths (jwalk + `std::fs`), so the storage flow above is
   sharpened:
   - **Primary — "All files access" (`MANAGE_EXTERNAL_STORAGE`):** granted via
     the system settings intent; watched roots are plain paths
     (`/storage/emulated/0/…`) walked exactly as on desktop. The in-app
     folder picker is then **app-built** (Kotlin in `ci/android/overlay`,
     listing directories with `java.io.File` under the granted scope),
     returning real paths.
   - **Fallback — scoped SAF tree picker** (Kotlin `ACTION_OPEN_DOCUMENT_TREE`)
     whose tree URI is mapped back to a real path (`DocumentsContract` →
     `/storage/emulated/0/…`) where possible; trees that cannot be mapped to
     a path are rejected with a clear message (never passed to the walker as
     `content://`).
   - Frontend `open({ directory: true })` calls get an Android alias routing
     to the app's own picker plugin (the pattern used by other Tauri Android
     apps), so call sites stay unchanged.

### Phone-test round 3 as-built (2026-12-22)

The seven reported bugs were fixed as follows (no Phase 3 work in this round):

1. **Launcher-mode relaunch freeze** — root cause: `open_window_on_start =
   !is_setup || app_mode == "app"` and launcher mode relies on the tray /
   Alt+Space to show the window, both `cfg(not(android))` — on Android the
   window was never shown. Fix: `KensakuConfig::normalize_platform()` clamps
   `app_mode` → `"app"` on Android at load **and** in both save paths (covers
   saved/stale "launcher" configs; the emulator smoke seeds "launcher" and
   asserts the clamp). The mode picker is hidden in Setup and Settings.
2. **~5s white screen** — the mount effect fired `checkForUpdates()` (network)
   before config loaded, and `run_doctor` (loads the semantic model) at mount.
   Fix: no update check on Android and none until config loads; doctor deferred
   2.5s past first paint; `index.html` shows an instant loading screen (removed
   at React mount). Rust logs `boot: … at Nms` phase timings to the crash log
   so the remaining webview cold start is measurable on the phone.
3. **Settings unusable on phone** — single column (nav becomes a top strip),
   safe-area padding, cheatsheet stacks under `md`.
4. **Desktop-only items removed on Android** — window mode + keep-running card,
   Alt+Space shortcut + start-at-login card, auto-update/auto-install toggles
   and update check/apply UI hidden; `updater_supported()` = false; the
   desktop updater can never run on Android (APK updates by sideloading).
5. **"4 issues" pill** — it is the Doctor warn+fail count (see the Arabic
   report for the enumerated checks).
6. **Emulator tests in android.yml** (x86_64 APK, Android 15). Checks read text
   out of the web page, since the freeze kept a live process with an empty
   window. Both jobs upload screenshots, UI dumps and logcat as artifacts.
   - `emulator` (required, `emulator-launch.sh`): fresh install, update from an
     old data folder, relaunch with a saved "launcher" config, cold relaunch,
     relaunch into the live process, an Arabic-named PDF opened by a separate
     app that must read the bytes, show in folder, Play services restart.
   - `emulator-ui` (not required, `emulator-ui.sh`): search, tap the result
     without and with a viewer, health page. `uiautomator` does not list the
     result card, so it is tapped by position.
   - The API 34 image is not used: its WebView 113 leaks a hold on the Play
     services font provider, so Android kills any app using it when they restart
     (fixed in WebView 116, chromium 498fed5c48).
7. **File open broken** — `FileShareProvider` (read-only ContentProvider,
   `/storage` + own data dir only) turns paths into `content://` URIs;
   `FileOpener`/`StoragePlugin.openFile`/`showInFolder` send ACTION_VIEW +
   `FLAG_GRANT_READ_URI_PERMISSION` with a MIME by extension (dirs via
   `vnd.android.document/directory`); `ActivityNotFoundException` → the
   frontend shows a translated "no app can open this file" message. Applied to
   all file types and "show in folder"; the index-membership guard in
   `open_file` is kept. `OpenProbeActivity` (debug builds only) lets the
   emulator drive "show in folder".
8. **Found by the emulator test** — words with synonyms (`resume`, `invoice`)
   only searched file contents, so a file without readable text was never found
   by its name; fixed in `query/intent.rs`.

### Phase 3 progress (started 2026-12-22)

Done:

1. **Startup timings on the Health page** — every step in ms since the launch
   was requested, the slowest marked, with "Copy timings". The emulator has too
   few files to show the ~5 s seen on the phone, so the slowest step is fixed
   after the phone's numbers arrive.
2. **Arabic and Hebrew PDFs** — `lopdf` returns glyphs in painted order, so
   Arabic words were indexed backwards, and it skips `/ActualText`, which
   browsers use for some Arabic fonts. `extract/pdf_rtl.rs` reads such pages in
   reading order. PDFs indexed before are read again once (`pdf-text-state`).
   Tested with PDFs from Chromium and ReportLab; **not tested with PDFs from
   Microsoft Word, LibreOffice or iPhone.** When a line mixes directions the
   words are right but their order across the parts may not be.
3. **`emulator-index` job (required)** — watches the whole shared storage;
   finds PDF, DOCX and text files by Arabic and English words inside them; new,
   renamed and deleted files, both while the app is open and after they changed
   while it was closed.
4. **Indexing while the app is closed (#43, #47)** — `IndexWork.kt` runs a scan
   every 6 hours at the earliest, first 6 hours after the app was opened, which
   scans by itself. The window and the job run in one process, so they share
   one `IndexerManager` (`indexer/owner.rs`); two of them failed with Tantivy's
   `LockBusy`. Tested by `tests/single_owner.rs` and by `emulator-index`, with
   the app closed and with both running. Android 12 and later refuse the
   foreground service while the app is closed; the job then has 10 minutes and
   the next one goes on. **Not tested on a phone**, where the maker's battery
   settings may delay or stop it.
5. **Battery-aware pacing on Android (#44, #45)** — `eco` mode slows the crawl
   on battery, and on Android the state comes from `BatteryManager` (no
   `/sys/class/power_supply` on a phone): `MainActivity.kt` reads the sticky
   `ACTION_BATTERY_CHANGED` and publishes it with `Os.setenv` — a JVM `setenv`
   reaches this process, so `util/power.rs` reads the flag with no JNI call —
   then keeps it current from the registered receiver. Two things were wrong
   and are fixed: the flag was only published *after* `super.onCreate`, i.e.
   after Rust had already started, so the first scan could begin with the
   fail-soft "on power" default (it is now published before, like the data-dir
   paths); and each scan's pacing cache started fresh, so the first 30 s of
   **every** scan ignored the battery entirely (`pacing_cache_start()`).
   `pacing_cache_start` and the flag mapping are host unit tests
   (`a_scan_starts_with_a_stale_pacing_reading`,
   `the_android_battery_flag_reads_as_on_power_unless_true`), and the required
   emulator job proves the chain end to end: `dumpsys battery unplug` +
   `set status 3`, `crawl_mode=eco` seeded, then it requires the boot line
   `battery on battery (before Rust starts)` *above* `boot: rust entry`, the
   paced scan to log `[Kensaku pacing] eco pacing on (mode eco, on battery
   true, …)`, and a newly added file to still become searchable — pacing is a
   delay, never a stop.
   **Verified (Android run #92, `9159f10`):** the required `Emulator indexing
   and search` job is green, and that step is three hard assertions, so green
   means the unplugged emulator produced the paced decision with the battery
   state known before Rust started. The line itself is the eleventh notice in
   that job and GitHub keeps ten, so read it in the `logcat.txt` of the
   `emulator-index-screens-and-logcat` artifact rather than in the annotations. The screen dump
   in the failing attempt that led here already showed the other half: on
   `dumpsys battery unplug` a running app logged `battery on battery
   (broadcast)`, so Kotlin-side detection was never in doubt.

Not done:

- Battery pacing is proven on the emulator, not on a phone: a real device's
  maker battery manager (Doze, "restrict background activity") can still delay
  or stop the work, and eco's charging constraint means closed-app scans wait
  for the charger. Both belong in the phone checklist, not in CI.
- Optimized arm64 release APK: built in CI, signed by the same fixed identity
  as debug; `android.yml` verifies both certificates against
  `ci/android/expected-signing-cert.txt` and `emulator-index` installs the
  release APK over the debug one without losing data. Phone install-over is
  confirmed by the user's own updates.
- Arabic spelling variants (أ/ا, ة/ه, diacritics) must match exactly until
  Phase 8 (#101).
- **TalkBack:** check on a phone that it reads the result cards. Android's
  `uiautomator` sometimes skips the container around them as "invisible" (seen
  in most runs, with WebView 124), although the page and the engine's own
  accessibility tree have the card. Whether TalkBack is affected is unknown.

### Phase 4 progress (started 2026-12-22)

Goal of the phase: PP-OCR running on the device, not only on desktop. The Rust
core already contains the whole pipeline (detector, recognizer, dictionary,
scanned-PDF OCR); what was missing on Android was the **runtime library**.

Done:

1. **`libonnxruntime.so` in the APK** — `onnxruntime-android:1.31.0` is a Gradle
   dependency of the overlay app, so AGP packs `lib/<abi>/libonnxruntime.so`
   for every ABI the build produces (arm64 for the phone, x86_64 for the
   emulator). Version 1.31 matches what the desktop bundles ship and what the
   `ort` crate (2.0.0-rc.15) requires; `runtime_probe` already rejected older
   libraries ("needs 1.31+"). `android.yml` fails in seconds if the pinned
   artifact disappears from Maven Central, and after the arm64 release build it
   lists the `.so` inside the APK, rejects a file under 3 MB, and requires
   `lib/arm64-v8a/libc++_shared.so` beside it (ONNX Runtime links the shared C++
   runtime; `tools/android-prepare.mjs` stages the NDK's copy and Gradle
   `pickFirsts` keeps that idempotent).
2. **Finding the library at runtime** (`src-tauri/src/ocr.rs`) — on Android
   `/proc/self/exe` is the zygote's `app_process64`, so the desktop rule ("next
   to the executable") looks in `/system/bin`. `android_lib_dir()` reads
   `/proc/self/maps` and takes the parent of any app `.so` under
   `/data/…/lib/<abi>/`; Android 10+ maps the libraries straight out of the APK
   (`…/base.apk!/lib/x86_64/…`), which is not a file path, so those entries are
   skipped and the probe falls back to `dlopen("libonnxruntime.so")` by bare
   soname, resolved by the app's linker namespace. The parser is unit-tested on
   the host with real maps content
   (`android_library_directory_comes_from_the_maps_file`), including the
   `base.apk!` shape.
   **Measured on the API 35 emulator (run #76):** `[Kensaku OCR] ONNX Runtime
   loaded by soname (libonnxruntime.so)` — the soname fallback is the path that
   runs on a modern Android, and `emulator-index` fails if that line never
   appears.
3. **Doctor** reports the new state without new code: the "OCR engine" check
   stops saying *ONNX Runtime could not be loaded* and instead names the next
   missing piece (the PP-OCR pack), which is what the Settings button downloads.
4. **Arabic: Tesseract4Android inside the APK** — `cz.adaptech.tesseract4android:4.9.0`
   (Tesseract 5.5.1 + Leptonica 1.85, from JitPack; `tools/android-prepare.mjs`
   adds the repository and bundles `ara` + `eng` from `tessdata_fast` as APK
   assets). The Rust image extractor keeps one `tesseract_ocr()` shape: on
   Android it calls the `kensaku-mob` plugin (`TessOcr.kt`: `tessStatus`,
   `tessPrepare`, `tessOcr`) instead of spawning a program, and
   `ocr_status()`/`download_ocr_language` report and install the language data
   from Settings. `std::env::temp_dir()` is `/data/local/tmp` on Android (not
   writable), so scanned PDF pages get their scratch PNG under the app's own
   config dir. Android's default engine is Tesseract
   (`default_ocr_engine`), and the engine choice is offered on phones again
   (Tesseract was hidden while it could not exist there). `android.yml` checks
   the JitPack artifact before the long build, requires `libtesseract.so`,
   `libleptonica.so` and `assets/tessdata/ara.traineddata` inside the release
   APK, and `emulator-index` now ends by pushing one Arabic image and failing
   unless the bridge logs a read (Rust → Kotlin → Tesseract) and the words come
   back in a search.
5. **Photos are read the way a viewer shows them** — a camera stores the pixels
   as the sensor saw them and keeps the rotation in EXIF `Orientation`, and
   Tesseract reads pixels only. `TessOcr.read` now decodes the file itself,
   applies the tag (`ROTATE_90/180/270`, the two flips and the two transposes),
   caps the long side at 3000 px (a 12 MP Bitmap is 48 MB of heap, and
   recognition gains nothing past that) and hands Tesseract a `Bitmap`. The
   committed fixture `ci/android/fixtures/arabic-rotated-photo.jpg` (pixels
   sideways, `Orientation=6`, built by `tools/arabic-ocr-spike/photo_fixture.py`)
   is pushed by `emulator-index`, which fails unless a word from it is
   searchable — i.e. unless the rotation is applied. Thumbnails follow the same
   tag in Rust (`decode_oriented`), so a photo's result-grid thumbnail is not
   sideways either.
   **Verified (Android runs #84 and #86, the second at `431b895`):** the
   required emulator job pushed the upright image and the sideways-stored
   photo; the embedded engine read both, and a word from each was searchable —
   the second only possible once the EXIF rotation is applied. Run #84 also
   proved the release APK carries `lib/arm64-v8a/libtesseract.so` +
   `libleptonica.so` and `assets/tessdata/ara.traineddata`, and that the word
   «كينساكو» read from `tools/arabic-ocr-spike/fixtures/clean_simple.png` finds
   the file. APK size grew by ~6 MB in both builds (debug arm64 71.9 → 77.5 MB,
   release arm64 30.0 → 36.0 MB: two native libraries plus ~3.3 MB of language
   data). The jobs that prove it are `Debug APK (arm64)` (artifact check) plus
   `Emulator indexing and search` (the bridge, the rotation and the search).
6. **The size the reader is allowed to see: 3000 px was losing the words**
   (2026-12-22, first real photos). Three photos taken with the phone this app
   runs on — a booklet held in the hand, a monitor showing shop software, a
   shelf of boxes — went through the same Tesseract 5 + `tessdata_fast` models
   the APK ships, at long sides from 1400 to 3000 px, with a word list per photo
   taken from what a person would actually search for:

   | photo | words found at 3000 px (shipped) | at 2000 px | time at 3000 → 2000 |
   |---|---|---|---|
   | booklet «تساهيل» (11 words to find) | 2 | **9** | 3.0 s → 2.1 s |
   | printed page on a desk (13) | 10 | **12** | 0.6 s → 0.3 s |
   | monitor (7) | 2 | 2 | 7.0 s → 3.6 s |
   | shelf of boxes (7) | 0 | 0 | 1.6 s → 1.1 s |

   So `MAX_LONG_SIDE` is 2000, not 3000 (`TessOcr.kt`). The page-segmentation
   default was not the problem — the input was too large for the line detector,
   and shrinking it to 2000 px is both more accurate here and ~2× faster.
   Shrinking further is not free: the page photo reads nothing at 1400 px, and a
   smaller copy of the same page reads nothing at 2000 either. That is why the
   emulator job now pushes `ci/android/fixtures/page-across-the-room.jpg`
   (`tools/arabic-ocr-spike/photo_of_page_fixture.py`: the printed page on a
   cluttered desk under uneven light, letters ~20 px after scaling) and requires
   «ديسمبر» from it — a net against over-downscaling, the obvious way to undo
   this win. `PSM_SINGLE_BLOCK` stays: `PSM_SPARSE_TEXT` was measured on the same
   photos and finds one more word on the booklet (10 of 11) but collapses on the
   page (6 of 13 against 12).
   **Honest floor:** the shelf photo yields no searchable word in any
   configuration (packaging logos, Chinese labels, half of it upside down) and
   the monitor yields «5250» only — a photo whose subject is not text stays
   unsearchable, and no setting changes that.
   **Verified (Android run #88, `54dc7d7`):** the required `Emulator indexing
   and search` job is green, and that job stops at the first `expect` that does
   not match, so green is the statement that all five searches found their file
   — «كينساكو» in the clean render, «المنتصف» in the sideways-stored photo, and
   «ديسمبر» in the new page-across-the-room fixture.

7. **Why a phone scan crawls where a laptop flies — three defects, all in the
   OCR stage** (2026-12-22, from the user's phone: «Reading inside documents
   55 of 5,124 files, ~1h 35m left»). A phone is slower than a laptop by
   nature — ARM cores at a fraction of the clock, `/sdcard` behind FUSE where
   every `open`/`read` crosses a userspace daemon, and a few GB of RAM instead
   of tens. But the scan was not merely slower, it was pathological, and the
   code said why:
   - **every image built and threw away a `TessBaseAPI`**: `init()` loads
     `ara`+`eng` from disk and builds the recogniser state (100–400 ms on a
     phone), and `read()` then called `recycle()`. On thousands of photos that
     is minutes of pure model loading, paid per file;
   - **`@Synchronized read()` plus `Executors.newSingleThreadExecutor()`**:
     one lock and one worker for every image, so eight cores recognized as
     one. OCR was the slowest stage of the scan *and* the only serial one;
   - **no per-image timing**, so the percentage could not be turned into a
     diagnosis.
   Fixed: `TessOcr` now keeps a pool of at most `MAX_ENGINES` (2) engines,
   each used by one thread at a time, built once and handed back (never
   recycled); the plugin's single worker became a fixed pool of the same size.
   Two is a memory decision — an engine holds ~30 MB of native state and the
   phone also carries the WebView and ONNX Runtime. The Rust side logs
   `tesseract4android read N chars in M ms`, which is the number the next phone
   report can be built on. `OCR_REVISION` is 3 now: the size change (2000 px)
   changes what OCR produces, so existing indexes re-read images once instead
   of keeping the text the old size made. The emulator job asserts reuse —
   fewer `tesseract engine #n ready` lines than `tesseract4android read`
   lines — and that at least two images were read.
   Verified on `0f6d8fb` (CI 51950806831 ✓, Android 51950806814 ✓ including the
   reuse assertion and the release install-over; Arabic OCR spike 51950806780
   ✓). The emulator's own OCR signature reads `tesseract:3:0`, which is the
   proof that an index built before this change will re-read its images once
   instead of keeping the old text. First cut of the Kotlin did not compile
   (a doc-comment lint in `ocr.rs`, and a counter named `read` beside
   `fun read`): the Rust job caught the first, the second was fixed before the
   build ever ran.
   **Not measured on the phone:** the speed-up is reasoned and structurally
   verified, not benchmarked on that SoC. Speed on a laptop is ~10× per core
   before any of this; what is planted here removes the *avoidable* factors,
   not the hardware gap.

Not done / not verified:

- **Nothing has run the engine on a phone yet.** The APK contains the runtime
  and the emulator can load it, but OCR quality, memory and speed on a real
  SoC are unmeasured — listed as untested in every report until a device run
  happens.
- **The pack download 10–20 MB over the phone's connection is untested**; the
  downloader uses the same TLS path as the model packs (webpki-roots on
  Android), which round 2 of phone testing exercised for the models only.
- **Arabic quality on real photos is measured against three photos, not a
  library.** The numbers in item 6 come from the phone's own camera, but they
  are a sample: one booklet, one monitor, one shelf, read on a desktop replica
  (tesseract.js 7 = Tesseract 5, same `tessdata_fast` files), not on the SoC.
  A run over the phone's real photo folder — with the words a person would
  search for written down first — is still the missing measurement.
- **No script routing yet.** The engine reads one image with one engine
  (`ara+eng` on the Tesseract path), so a Latin-only screenshot goes through
  the same engine; PP-OCR stays the better choice for those and is still
  selectable. Per-image routing (Latin → PP-OCR, Arabic → Tesseract) is not
  implemented.
- Indra OCR pack: the same runtime path, but its pack is large and its quality
  on Arabic is unmeasured; not wired to a default.
- Thumbnails for scanned pages still come from the existing preview path; no
  change was needed for this phase.

### Phase 5 progress — touch-first UI (started 2026-12-22)

The phase is a design pass over the same components (§5 row 62), not a rewrite,
so it lands in slices that each keep `tsc --noEmit`, `vitest run` and
`vite build` green (the CI `Web` job runs exactly those three).

Done in slice 1 — **the phone shell**:

1. **Bottom navigation** (`src/components/PhoneNav.tsx`, styles `.phone-nav` /
   `.phone-nav-item` in `App.css`): Home, Search, Settings as equal columns in
   the thumb zone, 56 px tall, `aria-current="page"` on the destination being
   shown, `aria-label` on the landmark. Home clears the query *and blurs the
   field* — leaving the keyboard up would make "home" look like "search" with
   nothing typed. It is not padded by `--safe-bottom`: the native window
   already pads the whole view for the gesture bar (`MainActivity` insets), and
   a second inset would lift the bar off the edge. Rendered only when
   `isAndroid()`, and only outside Settings (which owns the full screen and has
   its own close). The search field's settings gear is hidden on a phone —
   one destination, one way to reach it.
2. **Chips without a keyboard** (`CategoryChips`): excluding a category was
   Alt-click only, which no phone can do. A 500 ms press now excludes, with
   `pointerup`/`pointerout`/`pointercancel` cancelling so a scroll never
   toggles anything, and the click that ends a long press is swallowed instead
   of including the chip again. `aria-pressed` was added; the desktop keeps
   Alt-click unchanged.
3. **Touch rules in CSS** (`@media (hover: none)`, pointer media rather than a
   user-agent test): `.hover-reveal` is visible from the start (a finger never
   hovers, so anything hover-revealed was invisible), menu rows 44 px, pills
   and segments 36 px.
4. **Tests** (10 new, 89 total): `PhoneNav.test.tsx` (three destinations, one
   handler per tap, only the current destination announced, tap-target class
   rather than a 32 px `.btn`) and `CategoryChips.test.tsx` (tap, Alt-click,
   long press excludes once, cancel/leave before the threshold does nothing,
   `aria-pressed`).

**Verified (Android run #95, `c625d66`):** `CI #95` (Web: `tsc --noEmit`,
`vitest run` 89 tests, `vite build`), `Arabic OCR spike #91` and
`Android #95` are green, including the required `Emulator indexing and search`
and `Emulator launch and relaunch` jobs — so the new bar renders on the device
and the existing touch/UI assertions still pass with it in place. The first
attempt of that run died on an emulator infrastructure hiccup (the Pixel
Launcher ANR'd over the app and `wait_text` saw the dialog; the app's own
milestones show `home shown` at 1467 ms); `gh run rerun --failed` passed.

Still open in this phase: bottom sheets for the `@` scope picker and the `/`
command menu (rows are sized for touch, the containers are still popovers), the
selection FABs, swipe-to-dismiss for preview/details, the Android back gesture
(dismiss the top overlay before leaving the app — needs a `MainActivity` hook
plus a JS event, so it is its own slice), and the phone type scale (body copy is
still the desktop 13 px).

## 4. Build and CI (a phase is done only when this passes)

New workflow `.github/workflows/android.yml`:

- Trigger: PRs **and pushes to the session branch `arena/**`** (so it runs on
  `arena/bc53db66-kensaku` exactly). The existing `ci.yml` gets the same
  `arena/**` push branch added so the desktop jobs (web/rust/cli/windows) also
  run on this session branch — both workflow runs must be visible on the branch
  after every push, and green before a phase is done.
- `ubuntu-24.04`, JDK 17 (Temurin), Android SDK + NDK + CMake (cmdline tools),
  Rust stable + `aarch64-linux-android` target, Tauri's own Gradle-driven
  build (`bun run tauri android build --debug --target aarch64`).
- Frontend: `bun install --frozen-lockfile && bun run build`.
- Gradle builds **debug APK (arm64-v8a)**; the workflow uploads
  `app-debug.apk` (or `*-universal-debug.apk`) as an Actions artifact
  (`android-apk-debug-arm64`).
- Existing `ci.yml` (web + rust + cli + windows jobs) remains required for the
  desktop build — **desktop must stay green**.

### Signing: one fixed identity, key supplied by GitHub Secrets

Every CI APK — debug and release, both architectures — is signed with **one
fixed identity**, so a new APK **installs over the old one and the app data
(the index, settings, packs) survives**; only an uninstall wipes it. Same
`applicationId` (`com.gochi.kensaku`) + same certificate ⇒ install-over.

The keystore bytes come from the repository secrets, not from the checkout:

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | base64 of the PKCS12 keystore (one line, no wrapping) |
| `ANDROID_KEYSTORE_PASSWORD` | store password |
| `ANDROID_KEY_ALIAS` | key alias |
| `ANDROID_KEY_PASSWORD` | key password (defaults to the store password when empty) |
| `ANDROID_KEYSTORE_TYPE` | optional, `pkcs12` by default |

Flow: the `apk` job in `android.yml` passes the secrets as `ANDROID_*` env
vars → `tools/android-prepare.mjs` decodes `ANDROID_KEYSTORE_BASE64` into
`src-tauri/gen/android/keystore/upload.keystore` (inside the git-ignored
`gen/`, mode 0600) → the Gradle signing config in
`ci/android/overlay/app/build.gradle.kts` uses it, and the `release` build type
reuses the same signing config.

**Fallback (today):** `ci/android/debug.keystore` is still committed and is
used when the secret is absent, so local builds and CI stay green before the
secret is added, and **the certificate is the same either way** — switching to
the secret changes nothing for the phone.

**Guard:** `ci/android/expected-signing-cert.txt` holds the SHA-256 of that
certificate (`C6:7F:2D:87:…:1A:2C`). After building, `android.yml` compares the
debug and release certificates with each other **and** with that file, and
fails with an explicit message when they differ: an APK with another
certificate cannot install over the current app, so the phone would have to
uninstall and lose the index.

**Secrecy, stated honestly:** the keystore is already committed to a public
repository and stays in the git history even after the file is deleted. As a
secret it therefore buys tidiness (the key is no longer read from the
checkout), not confidentiality. A genuinely private key means a command that
no one else can sign with, and that requires **one uninstall** of the app on
the phone (data lost) to switch identity — and a new value in
`expected-signing-cert.txt`. The key's purpose is continuity, not secrecy; it
is the Android debug key (`CN=Android Debug`, alias `androiddebugkey`,
password `android`) and must never be used for anything but this sideload APK.

**Adding the secrets from a phone** (GitHub's mobile app cannot edit secrets;
use the browser):

1. Actions ▸ **Signing secret helper** ▸ *Run workflow*, input `confirm` = `yes`.
2. Open the finished run; its summary shows the four values in copyable code
   blocks. (That job only turns the committed keystore into the base64 text the
   form wants — it publishes nothing that is not already in the repository.)
3. Repository ▸ Settings ▸ *Secrets and variables* ▸ *Actions* ▸
   *New repository secret* → add `ANDROID_KEYSTORE_BASE64`,
   `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
4. Actions ▸ **Android** ▸ *Run workflow* → the log must say
   *Signing keystore: GitHub Secrets* and the certificate check must pass.
5. After that, `ci/android/debug.keystore` can be deleted from the repository in
   a separate commit (the history keeps it, so this is tidiness only).

`src-tauri/gen/android/` itself stays out of Git (the repository's `.gitignore`
excludes it): each build regenerates it from the CLI template pinned in
`bun.lock` and applies the committed `ci/android/overlay/` on top — the signing
config today, the tile/widget Kotlin and manifest entries in Phase 6.

Release signing with a private, play-grade key stays out of scope (§7); the
release APK here is the same code with optimizations, signed by the fixed
sideload identity.

## 5. Phases (small, each ends green + commit + Arabic report)

| Phase | Content | Done criteria |
|---|---|---|
| **1. Scaffold** | `tauri android init` template + committed `ci/android` overlay (fixed debug keystore + Gradle signing config), feature gates so the mobile target compiles an empty shell, `android.yml` (prepare → fixed-keystore debug APK arm64 build & upload) **and** `ci.yml` running on the session branch | Both workflow runs green on the branch; commit + Arabic report **ending with the phone-test checklist** |
| **1b. Arabic OCR spike (early — per approval #6)** | CI job: download `arabic_PP-OCRv5_mobile_rec` (+v3) ONNX and run them on rendered Arabic sample images with known ground truth — clean renders and degraded scans; measure CER **and** right-to-left correctness (character logical order after the Paddle arabic-dict reversal, line visual→logical bidi order, Arabic-Indic digits ٠–٩, Latin embedded in Arabic lines) | **Decision made 2026-12-22 by the pre-Phase-4 bake-off (run #76): Arabic engine = Tesseract (ara+eng)**, mean CER 0.16 vs PP-OCRv5 0.40, 6x faster and 2x smaller; PP-OCR keeps the Latin path it already serves. On Android that means Tesseract4Android, reached from Rust through the `mob` plugin — see §5 "Phase 4 progress" |
| **2. Core on mobile** | Data dir via app paths, config, single-Activity window, storage permission flow in setup, desktop-only crates gated (`tray-icon`, `global-shortcut`, `auto-launch`, `interprocess`, `open`, updater) | App launches on emulator; setup flow reachable; workflows green; desktop green. **As-built (2026-12-22):** `ci/android/overlay/…/mob/StoragePlugin.kt` + `src-tauri/src/mob.rs` (`kensaku-mob` plugin) expose `storage_status` / `request_storage` (All Files Access screen on API ≥ 30, app-settings on ≤ 29) and `pick_folder_native` (Kotlin picker → **real filesystem path**, `content://` never reaches the walker); manifest permissions patched by `tools/android-prepare.mjs` (MANAGE_EXTERNAL_STORAGE + legacy flag, idempotent). Data dir on Android = the app's internal storage, `/data/data/com.gochi.kensaku/files/kensaku`; an existing `Android/data/com.gochi.kensaku/files/kensaku` from an older build stays in use where file locks work there, otherwise its config is copied over and the index is rebuilt (`KENSAKU_DATA_DIR` + portable marker still win; shown in Doctor). `StorageScope` banner in SetupModal step 0 + Settings ▸ Indexing. The three phone notes (safe-area insets, desktop chrome hidden, folder picker) implemented. **Permission flow + picker = untested on device**. **Phone-test round 2 (2026-12-22):** (a) TLS downloads fixed — ureq `native-certs` builds an empty root store on Android (rustls-native-certs has no Android CA store); Android now verifies with webpki-roots while desktop keeps the OS store (`Cargo.toml` target-conditional feature; applies to all downloads, SHA-256 checks kept). hf-mirror.com is only a **fallback mirror** after huggingface.co (for regions where HF is blocked); the surfaced error named the mirror because it was the last attempt. (b) A failed OCR download no longer blocks setup — explicit "Skip OCR". (c) Tesseract hidden on Android (no native binary). (d) `FolderPickerActivity` (File-based) is the primary picker — storage root + Download selectable, SAF kept as fallback when storage is unreadable. |
| **3. Indexing + extraction** | Walker/arena/SQLite/Tantivy up on Android; all pure-Rust extractors (PDF, Office, EPUB/ODT/ODF, RTF, email, parquet, delimited, markdown, text/code); incremental + watcher + WorkManager/foreground service; battery pacing via BatteryManager; crawl modes | Workflows green; **tests** (Rust unit + fixture extraction on host) pass; on-device indexing *documented as untested* unless a device run happens. **Battery pacing (2026-12-22):** `BatteryManager`-backed through `MainActivity.kt`, eco mode paces the open-app scan, proven end to end on the emulator (`dumpsys battery unplug`) — see §3 item 5 |
| **4. OCR on-device** | `libonnxruntime.so` arm64 in `jniLibs`, `ort` load path, PP-OCRv6 packs, Indra pack, scanned-PDF OCR, thumbnails; Arabic rec pack per the 1b verdict (or Tesseract4Android contingency); graceful degradation when runtime missing | Workflows green (APK contains the .so); OCR engine self-checks in `Doctor`; device behavior listed as untested pending hardware. **As-built (2026-12-22):** the runtime ships as the `onnxruntime-android:1.31.0` Gradle dependency, `ocr.rs` finds it through `/proc/self/maps` with a `dlopen`-by-soname fallback (unit-tested parser), `android.yml` verifies the artifact before the long build and the `.so` inside the APK after it. Packs and device quality remain open — see "Phase 4 progress". **Arabic on-device (2026-12-22):** Tesseract4Android 4.9.0 embedded behind the `mob` plugin, `ara`+`eng` bundled as APK assets, Android default engine = Tesseract, engine choice restored on phones; the emulator job reads one Arabic image and searches its words |
| **5. Touch-first UI** | Phone layouts, bottom sheets, touch targets, list/grid, previews, details, home, chips/facets with touch include/exclude, themes, safe areas, back gestures, keyboard parity | `bun run test` (vitest) green incl. new RTL-safe component tests; workflows green. **As-built (2026-12-22, slice 1):** bottom navigation (Home/Search/Settings, 56 px, `aria-current`), chips excluded by a 500 ms press where there is no Alt key, `@media (hover: none)` rules so nothing is hover-only, 10 new component tests (89 total) — see "Phase 5 progress". Sheets, FABs, swipe-to-dismiss, the back gesture and the phone type scale are still open |
| **6. Tile + widget + shortcuts** | Kotlin: two TileServices (Open Kensaku / Pause-Resume indexing), search-bar-shaped button widget (opens app keyboard-focused), static/dynamic shortcuts; replaces tray/hotkey in the settings UI | Workflows green (manifest merges); components smoke-tested via Android lint/unit where possible |
| **7. Agents** | Local HTTP/MCP server toggle (127.0.0.1, token, off by default), settings panel; CLI/stdio sections hidden on Android | Workflows green; HTTP surface covered by Rust tests (existing `agent` tests run on host) |
| **8. Arabic** | `ar` locale (10 namespaces), RTL audit, Arabic normalization in tokenizer/folding/fuzzy, Arabic intent keywords, Arabic OCR pack wiring (per 1b verdict), Arabic meaning model wiring (potion-multilingual-128M, item 101b) with an Arabic semantic-jump test, Arabic fixtures | vitest + Rust tests with Arabic fixtures green; workflows green |
| **9. Polish + docs** | Doctor/Stats adapted, update-check flow, ANDROID_PLAN.md updated to as-built, untested list finalized, README Android section, license header check | `android.yml` + `ci.yml` green; final Arabic report listing everything tested vs untested |

**Every phase report ends with a «ما يجب تجربته على هاتفك» checklist** — exact,
numbered steps (install-over, what to open, what to observe).

### Phase 1b spike — Arabic OCR (implementation record)

Spike lives in `tools/arabic-ocr-spike/` (committed fixtures + scripts; models
are never committed — CI downloads them). CI job: `.github/workflows/arabic-ocr.yml`
("Arabic OCR spike"), runs on every push alongside the other workflows.

- **Engine under test:** PP-OCRv5 mobile — `ch_PP-OCRv5_det_mobile` (det) +
  `arabic_PP-OCRv5_rec_mobile` (rec) via RapidOCR + onnxruntime, Arabic dict
  `ppocr/utils/dict/arabic_dict.txt` (405 B, committed). cls disabled.
  **Early finding (run 50932407787):** RapidOCR 3.10+ has built-in RTL
  handling — Arabic recognition requires the optional `rapidocr[rtl]` extra
  (`python-bidi`) and the engine itself does bidi reordering of rec output;
  the spike measures whether that output is actually logical order.
  SHA-256 of the ONNX files is printed per run and checked against the pinned
  mirror (alhusamia/nazra-models v1 = RapidOCR v3.10.0 copies): rec
  `c1192e63…44e9295`, det `4d97c44a…5c6ae78ae`.
- **Fixtures** (rendered from `expected.json` with Amiri SIL OFL 1.1):
  `clean_simple` (مرحبا بك في تطبيق كينساكو), `mixed_latin` (التقرير النهائي نسخة v2
  لعام 2026), `digits_arabic` (الرصيد هو ١٢٣٤٥٦٧٨٩٠ ريال), `multiline_rtl` (3 lines,
  top→bottom order + RTL logical order), `degraded_scan` (blur + noise + skew +
  JPEG q38 phone-scan simulation).
- **Metrics per fixture:** CER raw and CER normalized (أإآ→ا, ة→ه, ى→ي, strip
  diacritics/tatweel), reversed-output detection (logical vs visual order),
  multi-line ordering, Arabic-Indic digit-run fidelity. Results land in
  `out/results.json` (CI artifact `arabic-ocr-spike-results`) + the job summary.
- **Verdict (measured 2026-12-22, "Arabic OCR spike" run #76): the Arabic
  engine is Tesseract (ara+eng).** PP-OCRv5 with the Arabic recogniser loses on
  the same fixtures and the same ground truth — mean CER **0.40 vs 0.16** — it
  is **6x slower** (1322 vs 226 ms per megapixel) and **2x bigger** (12.2 vs
  5.3 MB), and it fails exactly where Arabic indexing needs it (clean line
  0.32 vs 0.04, degraded scan 0.70 vs 0.10, phone screenshot 0.24 vs 0.08).
  The earlier "keep PP-OCRv5" verdict stays withdrawn. On Android "Tesseract"
  cannot be the desktop CLI, so the Arabic path is **Tesseract4Android**
  (embedded library, `cz.adaptech.tesseract4android`), reached from Rust
  through the `mob` Kotlin plugin; the PP-OCR packs stay for Latin-script text
  and as the engine that is already wired. Evidence and the decision table:
  "Pre-Phase-4 engine bake-off" below.

  Measured 2026-12-22 (runs 50933538493 / 50934618027; merged-line rec recipe
  above; data only, NOT a verdict):

  | fixture | expected | actual (merged rec) | CER norm |
  |---|---|---|---|
  | clean_simple | مرحبا بك في تطبيق كينساكو | مرحبا بك في تطب (tail lost — det gap) | 0.40 |
  | mixed_latin | التقرير النهائي نسخة v2 لعام 2026 | تقرير النهائي ا التقرير (inline Latin skipped) | 0.52 |
  | digits_arabic | الرصيد هو ١٢٣٤٥٦٧٨٩٠ ريال | لرصيد هو٨٩ ريا (digits partial) | 0.44 |
  | **multiline_rtl** | 3 lines | **3 lines, ~perfect (الثاث/الثالث = 1 char)** | **0.02** |
  | degraded_scan | يحتفظ كينساكو بالفهرس… | noisy scramble (fragment join = 0.35) | 0.75 |

  - **RTL order: SOLVED.** Line order top→bottom preserved; word order logical
    (RapidOCR applies python-bidi; the Rust port must replicate visual→logical
    word reordering — `run_spike.visual_to_logical` is the reference spec, with
    a parity test planned in Phase 3/4 on these same fixtures).
  - **Model identity verified**: both ONNX SHA-256 match the pinned mirror.
  - Forced `arabic_dict.txt` vs ONNX-embedded charset: identical results (the
    ONNX embeds its charset; `rec_keys_path` is ignored) — no dict risk.
  - Known model limits confirmed: **arabic_PP-OCRv5_mobile rec skips inline
    Latin words** (mixed_latin) and recovers **Arabic-Indic digits only
    partially** (١٢٣٤٥٦٧٨٩٠ → ٨٩). Degraded scans (heavy noise+skew+JPEG) stay
    hard (0.75 merged, 0.35 at fragment level).

  **Mitigations specified for Phases 3/4** (from the spike evidence):
  1. line-merge det fragments into y-band strips + sliding-window rec
     (chunks ≤ 6.5× height, 25% overlap, whitespace-snapped boundaries);
  2. strip extent from the band's **ink columns**, not only fragment boxes
     (fixes the clean_simple tail loss — det missed the leftmost word);
  3. mixed Arabic+Latin lines: second pass with `en_PP-OCRv5_rec` on boxes the
     Arabic model skipped, then merge;
  4. search-side normalization indexes both Arabic-Indic ٠–٩ and Western 0–9
     forms (covers partial digit runs);
  5. noisy scans: keep fragment-level candidates as fallback (fragment join
     beat merged rec on degraded_scan: 0.35 vs 0.75).
  - RapidOCR porting gotcha (Python reference only): `use_det/use_cls` flags
    persist on the engine (`update_params` writes `self.use_det`) — the Rust
    port has no such issue, noted for the parity harness.
  - Model download in the app: modelscope URL pinned to `resolve/v3.10.0/…`;
    the app should mirror/pin both ONNX files with these SHA-256 in the pack
    downloader (never commit models).

### Pre-Phase-4 engine bake-off (user requirement, 2026-12-22 — blocking Phase 4)

Phase 4 (OCR on-device) must not start until this bake-off is done and the
engine is **chosen by the numbers** (not by narrative).

**Done 2026-12-22** (`tools/arabic-ocr-spike/bakeoff.py`, "Arabic OCR spike"
run #76; tables are published as annotations and `out/bakeoff.json` is the
artifact). Verdict: **Tesseract (ara+eng)**, mean CER 0.16 vs PP-OCRv5 0.40.

| fixture | PP-OCRv5 (ink extent) | Tesseract (ara+eng) |
|---|---|---|
| clean_simple | 0.32 | **0.04** |
| mixed_latin | 0.52 | **0.21** |
| digits_arabic | 0.44 | **0.40** |
| multiline_rtl | 0.02 | 0.02 |
| degraded_scan | 0.70 | **0.10** |
| screenshot_app | 0.24 | **0.08** |
| screenshot_doc | 0.58 | **0.24** |
| **mean** | **0.40** | **0.16** |

Speed and size: PP-OCR 1322 ms/MP and 12.2 MB (det+rec) vs Tesseract 226 ms/MP
and 5.3 MB (ara+eng traineddata). Both engines keep RTL word order on every
fixture (the reversal probe found none). PP-OCR is scored on the better of its
raw and word-reordered output, so the comparison does not punish it for the
order the app fixes afterwards.

**Root cause of the clean-line cut-off (deliverable 1): partially found, fix
insufficient.** The detector drops the last word (`clean_simple` has 4
fragments for 5 words, and the band's ink columns are wider than the union of
the boxes), and measuring the strip from its ink instead of the boxes recovers
part of it (CER 0.40 -> 0.32) — but the recogniser still truncates and shifts
the first word, so a clean line never reaches the < 0.05 the gate asks for.
Where the band also contains non-text ink (paper shadow in `screenshot_doc`,
noise in `degraded_scan`) the ink extent makes things worse (0.42 -> 0.58,
0.67 -> 0.70). Conclusion: line-merge post-processing is not enough to rescue
the Arabic recogniser; the gate is met by choosing the engine that reads clean
lines at 0.04.

Caveat, stated plainly: seven fixtures is a small corpus, dominated by one
font (Amiri Naskh) and rendered text. The margin (0.16 vs 0.40, plus 6x speed)
is far larger than the corpus size can explain, but real photographed Arabic
documents should be re-measured on the phone once Tesseract4Android is in.

Deliverables, all in the `tools/arabic-ocr-spike/` CI harness so results are
reproducible:

1. **Root-cause the clean-line cut-off / over-fragmentation** (clean_simple
   tail loss; det word-fragmentation; the 8×8-crop bug class): instrumented
   det output (box coords, scores), and the ink-column strip-extent fix
   measured — clean samples must reach low CER (< 0.05) or the fix is
   documented as insufficient.
2. **Tesseract comparison on the SAME fixtures, `ara+eng`** (e.g.
   `tesserocr`/`pytesseract` in CI with `tesseract-ocr-ara`+`eng` traineddata):
   same expected.json, same CER (raw + normalized) + RTL-order probes.
3. **Real-looking screenshots**: add fixtures that look like real phone
   screenshots/photos of Arabic documents and Arabic UI screens (rendered
   pseudo-screenshots with UI chrome, anti-aliased small text, subtle
   compression — not just Amiri on white), same ground truth discipline.
4. **Decision table**: per-fixture CER PP-OCRv5 vs Tesseract(ara+eng), plus
   rec speed per megapixel and model sizes; ties broken by RTL-order
   correctness, then size/speed. The winner is recorded here as THE Arabic
   engine (the loser may still serve as fallback/contingency).

## 6. Testing policy (no feature is claimed without evidence)

- **Tested (automated, every phase):** Rust unit/integration tests (host),
  vitest frontend tests, TypeScript type-check, Android debug APK build.
- **Tested (hardware, when an emulator run is possible in CI):** app launch,
  permission flow, widget/tile manifest correctness.
- **User device testing (every phase):** each phase report ends with a precise
  «ما يجب تجربته على هاتفك» checklist; findings from that checklist feed the
  next phase.
- **Untested until a real device is available** (will be re-listed in every
  report): real OCR quality on-device, ONNX runtime load on real SoCs, battery
  pacing behavior, inotify longevity under Doze, widget/tile interaction,
  Arabic RTL rendering on real screens, APK install-update flow, performance
  on phone-class I/O. Nothing in these categories will be claimed as "works".

## 7. Out of scope

- Google Play distribution, Play policy compliance (this build targets
  sideloading), Play billing/updates.
- A private, play-grade release signing key: the sideload APK is signed by the
  one fixed identity in §4, supplied by GitHub Secrets, for install-over
  continuity only.
- iOS.
- Rewriting the core in Kotlin/Java (forbidden by the goal).
- External extractor executables, Tesseract, MCP stdio, CLI binaries on-device.
