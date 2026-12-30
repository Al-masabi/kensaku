import { describe, expect, it, afterEach } from "vitest";
import { isAndroid, resetPlatformCache } from "./platform";

afterEach(() => {
  resetPlatformCache();
});

describe("isAndroid", () => {
  it("detects the Android WebView user agent", () => {
    expect(
      isAndroid(
        "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36",
      ),
    ).toBe(true);
  });

  it("is false for desktop webviews", () => {
    expect(
      isAndroid(
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)",
      ),
    ).toBe(false);
    expect(
      isAndroid(
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Tauri/2",
      ),
    ).toBe(false);
    expect(
      isAndroid(
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36",
      ),
    ).toBe(false);
  });

  it("is case-insensitive", () => {
    expect(isAndroid("android WebView")).toBe(true);
  });

  it("memoizes the ambient navigator value", () => {
    expect(typeof isAndroid()).toBe("boolean");
    expect(isAndroid()).toBe(isAndroid());
  });
});
