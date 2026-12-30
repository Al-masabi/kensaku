/* Mobile platform detection.

   The Tauri Android WebView reports a user agent containing "Android"; the
   desktop webviews (WKWebView/WebKitGTK/WebView2) never do. This drives the
   phone-only UI rules from ANDROID_PLAN.md §3 "Phase 2 notes": no desktop
   window chrome (minimize button, traffic-light dots) and safe-area insets
   on Android. Synchronous and dependency-free; tests inject the UA. */

let cached: boolean | null = null;

export function isAndroid(userAgent?: string): boolean {
  if (userAgent === undefined && cached !== null) return cached;
  const ua =
    userAgent ??
    (typeof navigator !== "undefined" ? navigator.userAgent : "");
  const result = /Android/i.test(ua);
  if (userAgent === undefined) cached = result;
  return result;
}

/** Test hook: forget the memoized value. */
export function resetPlatformCache(): void {
  cached = null;
}
