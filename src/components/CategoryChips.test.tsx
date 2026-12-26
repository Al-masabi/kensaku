// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { SearchResult } from "../types";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

import { CategoryChips, LONG_PRESS_MS } from "./CategoryChips";

/* Excluding a category is Alt-click on a desktop and a long press on a phone
 * (ANDROID_PLAN.md §5 row 62). Both paths feed the same `onToggle(id, alt)`,
 * and a long press must not also count as the click that follows it. */

let root: Root | null = null;

const results = [{ path: "/a.pdf", filename: "a.pdf", file_size: 1, modified: 0, is_dir: false }] as unknown as SearchResult[];

function mount(onToggle = vi.fn()) {
  const container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  act(() => {
    root!.render(
      <CategoryChips
        results={results}
        selected={new Set()}
        excluded={new Set()}
        onToggle={onToggle}
      />,
    );
  });
  return { container, onToggle };
}

const chip = (container: HTMLElement, label = "categories.doc") =>
  [...container.querySelectorAll<HTMLButtonElement>("button")].find(
    (b) => b.textContent?.includes(label),
  )!;

const pointer = (el: HTMLElement, type: string) =>
  act(() => {
    el.dispatchEvent(new MouseEvent(type, { bubbles: true }));
  });

beforeEach(() => {
  document.body.innerHTML = "";
  vi.useFakeTimers();
});

afterEach(() => {
  vi.useRealTimers();
  act(() => root?.unmount());
  root = null;
  document.body.innerHTML = "";
});

describe("CategoryChips", () => {
  it("includes on a tap", () => {
    const { container, onToggle } = mount();
    act(() => chip(container).dispatchEvent(new MouseEvent("click", { bubbles: true })));
    expect(onToggle).toHaveBeenCalledWith("doc", false);
  });

  it("includes on Alt-click, the desktop shortcut", () => {
    const { container, onToggle } = mount();
    act(() =>
      chip(container).dispatchEvent(new MouseEvent("click", { bubbles: true, altKey: true })),
    );
    expect(onToggle).toHaveBeenCalledWith("doc", true);
  });

  it("excludes after a long press, without a second toggle from the click", () => {
    const { container, onToggle } = mount();
    const target = chip(container);

    pointer(target, "pointerdown");
    act(() => {
      vi.advanceTimersByTime(LONG_PRESS_MS);
    });
    expect(onToggle).toHaveBeenCalledWith("doc", true);

    pointer(target, "pointerup");
    pointer(target, "click");
    // One gesture, one toggle: the click that ends the press is not a second.
    expect(onToggle).toHaveBeenCalledTimes(1);
  });

  it("does not exclude when the gesture is cancelled before the threshold", () => {
    const { container, onToggle } = mount();
    const target = chip(container);

    pointer(target, "pointerdown");
    act(() => {
      vi.advanceTimersByTime(LONG_PRESS_MS - 50);
    });
    // A finger that starts scrolling gets pointercancel from the browser; the
    // press must not turn into an exclude halfway through the scroll.
    pointer(target, "pointercancel");
    act(() => {
      vi.advanceTimersByTime(LONG_PRESS_MS);
    });
    expect(onToggle).not.toHaveBeenCalled();
  });

  it("does not exclude when the pointer leaves the chip", () => {
    const { container, onToggle } = mount();
    const target = chip(container);

    pointer(target, "pointerdown");
    act(() => {
      vi.advanceTimersByTime(LONG_PRESS_MS - 50);
    });
    // React reports pointerleave through the bubbling pointerout event.
    pointer(target, "pointerout");
    act(() => {
      vi.advanceTimersByTime(LONG_PRESS_MS);
    });
    expect(onToggle).not.toHaveBeenCalled();
  });

  it("marks the chip as pressed for accessibility", () => {
    const { container } = mount();
    expect(chip(container).getAttribute("aria-pressed")).toBe("false");
  });
});
