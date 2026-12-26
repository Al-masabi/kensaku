// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

import { PhoneNav } from "./PhoneNav";

/* The bottom bar is the only navigation a phone has (ANDROID_PLAN.md §5 row
 * 62), so the test is about what a thumb can do: every destination exists,
 * one tap calls exactly one handler, the current one is announced, and the
 * bar keeps its tap-target class rather than a desktop control height. */

let root: Root | null = null;

function mount(props: Partial<React.ComponentProps<typeof PhoneNav>> = {}) {
  const container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  const handlers = {
    onHome: vi.fn(),
    onSearch: vi.fn(),
    onSettings: vi.fn(),
  };
  act(() => {
    root!.render(<PhoneNav active="home" {...handlers} {...props} />);
  });
  return { container, ...handlers };
}

const tab = (container: HTMLElement, name: string) =>
  container.querySelector<HTMLButtonElement>(`button[data-tab="${name}"]`)!;

beforeEach(() => {
  document.body.innerHTML = "";
});

afterEach(() => {
  act(() => root?.unmount());
  root = null;
  document.body.innerHTML = "";
});

describe("PhoneNav", () => {
  it("offers home, search and settings as one navigation landmark", () => {
    const { container } = mount();
    const nav = container.querySelector("nav")!;
    expect(nav.getAttribute("aria-label")).toBe("nav.label");
    expect(container.querySelectorAll("button")).toHaveLength(3);
    expect([...container.querySelectorAll("button")].map((b) => b.dataset.tab)).toEqual([
      "home",
      "search",
      "settings",
    ]);
  });

  it("calls one handler per tap", () => {
    const { container, onHome, onSearch, onSettings } = mount();
    act(() => tab(container, "home").click());
    act(() => tab(container, "search").click());
    act(() => tab(container, "settings").click());
    expect(onHome).toHaveBeenCalledTimes(1);
    expect(onSearch).toHaveBeenCalledTimes(1);
    expect(onSettings).toHaveBeenCalledTimes(1);
  });

  it("announces only the destination being shown", () => {
    const { container } = mount({ active: "search" });
    expect(tab(container, "search").getAttribute("aria-current")).toBe("page");
    expect(tab(container, "home").getAttribute("aria-current")).toBeNull();
    expect(tab(container, "settings").getAttribute("aria-current")).toBeNull();
  });

  it("keeps a thumb-sized item instead of a desktop control", () => {
    const { container } = mount();
    // The height lives in App.css (.phone-nav-item, 56px); the class is the
    // contract, and a component that renders a 32px `.btn` instead would be a
    // shrunken desktop window.
    for (const button of container.querySelectorAll("button")) {
      expect(button.className).toContain("phone-nav-item");
      expect(button.className).not.toContain("btn-icon");
    }
    expect(container.querySelector("nav")!.className).toContain("phone-nav");
  });
});
