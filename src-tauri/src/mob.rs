//! Android storage bridge (ANDROID_PLAN.md §3 "Phase 2 notes").
//!
//! Registers the app's Kotlin plugin `com.gochi.kensaku.mob.StoragePlugin`
//! (shipped via `ci/android/overlay`) as a Tauri plugin and exposes blocking
//! calls to it: storage-access status, the system grant screen, and a
//! real-path folder picker (a File-based activity where shared storage is
//! readable — the SAF tree picker hides the storage root and Download — with
//! an ACTION_OPEN_DOCUMENT_TREE fallback). Tree URIs are mapped through
//! DocumentsContract to filesystem paths and rejected when unmappable — the
//! Rust walker only ever sees real paths (never `content://`).
//!
//! On desktop this plugin is a no-op: the desktop build has direct
//! filesystem access and uses the dialog plugin's folder picker.

use tauri::{
    Runtime,
    plugin::{Builder, TauriPlugin},
};

/// Identifies the Kotlin plugin class (package + class name).
#[cfg(target_os = "android")]
const PLUGIN_IDENTIFIER: &str = "com.gochi.kensaku.mob";

/// Result of the storage checks (`storage_status` / `request_storage`).
#[derive(Debug, serde::Serialize)]
pub struct StorageStatus {
    /// "all-files" (API 30+), "legacy" (API 24–29), or "desktop".
    pub mode: String,
    pub granted: bool,
}

impl StorageStatus {
    pub fn desktop() -> Self {
        Self {
            mode: "desktop".to_string(),
            granted: true,
        }
    }

    #[cfg(target_os = "android")]
    pub fn from_plugin(value: &serde_json::Value) -> Self {
        Self {
            mode: value
                .get("mode")
                .and_then(|v| v.as_str())
                .unwrap_or("unknown")
                .to_string(),
            granted: value
                .get("granted")
                .and_then(|v| v.as_bool())
                .unwrap_or(false),
        }
    }
}

/// The app handle, kept for code that runs off the UI thread.
///
/// The OCR path is reached from indexer threads, which have no `AppHandle` to
/// hand: the plugin setup stores one here once (Android only).
#[cfg(target_os = "android")]
static APP_HANDLE: std::sync::OnceLock<tauri::AppHandle> = std::sync::OnceLock::new();

/// Handle to the Kotlin `StoragePlugin` (Android only).
#[cfg(target_os = "android")]
pub struct Mob<R: Runtime>(tauri::plugin::PluginHandle<R>);

#[cfg(target_os = "android")]
impl<R: Runtime> Mob<R> {
    fn call(&self, method: &str) -> Result<serde_json::Value, String> {
        self.call_with(method, serde_json::Value::Null)
    }

    fn call_with(
        &self,
        method: &str,
        payload: serde_json::Value,
    ) -> Result<serde_json::Value, String> {
        let handle = &self.0;
        let result = handle.run_mobile_plugin::<serde_json::Value>(method, payload);
        result.map_err(|e| e.to_string())
    }
}

#[cfg(target_os = "android")]
pub fn check_storage(app: &tauri::AppHandle) -> Result<serde_json::Value, String> {
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(app);
    mob.call("checkStorage")
}

#[cfg(target_os = "android")]
pub fn request_storage(app: &tauri::AppHandle) -> Result<serde_json::Value, String> {
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(app);
    mob.call("requestStorage")
}

/// Opens the real-path folder picker and returns the picked path. `labels`
/// optionally carries UI strings for the picker screen.
#[cfg(target_os = "android")]
pub fn pick_folder(
    app: &tauri::AppHandle,
    labels: Option<serde_json::Value>,
) -> Result<String, String> {
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(app);
    let payload = labels.unwrap_or_else(|| serde_json::json!({}));
    let value = mob.call_with("pickFolder", payload)?;
    value
        .get("path")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string())
        .ok_or_else(|| "folder picker returned no path".to_string())
}

/// Opens a file through the Android intent system via our FileShareProvider
/// (`content://` + ACTION_VIEW + read grant). Error codes: "no-app" (no
/// viewer installed) or "missing".
#[cfg(target_os = "android")]
pub fn open_file(app: &tauri::AppHandle, path: &str) -> Result<(), String> {
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(app);
    mob.call_with("openFile", serde_json::json!({ "path": path }))
        .map(|_| ())
}

/// Reveals a path in the system file browser. Same error codes as
/// [`open_file`].
#[cfg(target_os = "android")]
pub fn show_in_folder(app: &tauri::AppHandle, path: &str) -> Result<(), String> {
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(app);
    mob.call_with("showInFolder", serde_json::json!({ "path": path }))
        .map(|_| ())
}

/// Keeps the app handle, so code on indexer threads can reach the plugin.
///
/// Called once from the app's setup: the plugin's own setup is generic over the
/// runtime, and the OCR bridge works with the concrete `Wry` handle.
#[cfg(target_os = "android")]
pub fn remember_app(app: &tauri::AppHandle) {
    let _ = APP_HANDLE.set(app.clone());
}

/// Status of the embedded Tesseract and its language data (Android only).
///
/// `ready` is false until `ara`/`eng` traineddata are on disk; the download
/// happens on the first [`ocr_text`] call.
#[cfg(target_os = "android")]
pub fn tess_status() -> Result<serde_json::Value, String> {
    let app = APP_HANDLE
        .get()
        .cloned()
        .ok_or_else(|| "the Android plugin is not ready yet".to_string())?;
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(&app);
    mob.call("tessStatus")
}

/// Reads text from one image with the embedded Tesseract (Android only).
///
/// The first call downloads the Arabic and English language data; the error
/// then says "download failed for …", which callers report as *retry later*
/// rather than "no text in this image".
#[cfg(target_os = "android")]
pub fn ocr_text(path: &str) -> Result<String, String> {
    let app = APP_HANDLE
        .get()
        .cloned()
        .ok_or_else(|| "the Android plugin is not ready yet".to_string())?;
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(&app);
    let value = mob.call_with("tessOcr", serde_json::json!({ "path": path }))?;
    Ok(value
        .get("text")
        .and_then(|v| v.as_str())
        .unwrap_or_default()
        .to_string())
}

/// Downloads the embedded Tesseract's `ara`/`eng` language data if needed and
/// returns the tessdata directory (Android only).
///
/// Settings' "download" button calls this through `download_ocr_language`;
/// OCR itself also calls it implicitly on the first image.
#[cfg(target_os = "android")]
pub fn tess_prepare() -> Result<std::path::PathBuf, String> {
    let app = APP_HANDLE
        .get()
        .cloned()
        .ok_or_else(|| "the Android plugin is not ready yet".to_string())?;
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(&app);
    let value = mob.call("tessPrepare")?;
    let dir = value
        .get("dataPath")
        .and_then(|v| v.as_str())
        .ok_or_else(|| "the OCR plugin returned no data path".to_string())?;
    Ok(std::path::PathBuf::from(dir).join("tessdata"))
}

/// Matches the native shell (loading screen background, system-bar icons) to
/// the app theme. Cosmetic, so a failure is only logged.
#[cfg(target_os = "android")]
pub fn set_theme(app: &tauri::AppHandle, theme: &str) {
    let mob = tauri::Manager::state::<Mob<tauri::Wry>>(app);
    if let Err(e) = mob.call_with("setTheme", serde_json::json!({ "theme": theme })) {
        crate::say_err!("[Kensaku] could not apply the native theme: {e}");
    }
}

/// Initializes the plugin. On Android this instantiates the Kotlin class;
/// on desktop it registers nothing.
pub fn init<R: Runtime>() -> TauriPlugin<R> {
    let builder = Builder::new("kensaku-mob");
    #[cfg(target_os = "android")]
    let builder = builder.setup(|app, api| {
        use tauri::Manager;
        let handle = api
            .register_android_plugin(PLUGIN_IDENTIFIER, "StoragePlugin")
            .map_err(|e| e.to_string())?;
        app.manage(Mob(handle));
        Ok(())
    });
    builder.build()
}
