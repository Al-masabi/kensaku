import { invoke } from "@tauri-apps/api/core";
import { scriptStarted } from "./bootClock";

export interface BootMark {
  name: string;
  at_ms: number;
}

export interface BootReport {
  version: string;
  files: number;
  folders: number;
  semantic_units: number;
  marks: BootMark[];
}

/** Runs after the app is usable, so it is not part of the wait. */
export const BACKGROUND_MARK = "background scan finished";

/** Sends milestones only the page can see: name and Unix time in ms. */
export function reportBoot(...marks: [string, number][]) {
  invoke("report_boot", { marks }).catch(() => undefined);
}

/** What the browser itself recorded while it opened the page. */
export function pageMarks(): [string, number][] {
  const marks: [string, number][] = [["page opened", performance.timeOrigin]];
  const add = (name: string, at: number | undefined) => {
    if (at) marks.push([name, performance.timeOrigin + at]);
  };
  const page = performance.getEntriesByType("navigation")[0] as
    | PerformanceNavigationTiming
    | undefined;
  add("html received", page?.responseEnd);
  add("splash painted", performance.getEntriesByName("first-contentful-paint")[0]?.startTime);
  const script = document.querySelector<HTMLScriptElement>('script[type="module"][src]');
  const file = script && performance.getEntriesByName(script.src)[0];
  add("script received", (file as PerformanceResourceTiming | null | undefined)?.responseEnd);
  marks.push(["script started", scriptStarted]);
  return marks;
}

export interface BootStep extends BootMark {
  /** Time since the previous milestone. */
  took_ms: number;
  slowest: boolean;
}

export function bootSteps(marks: BootMark[]): BootStep[] {
  const steps = marks.map((mark, i) => ({
    ...mark,
    took_ms: mark.at_ms - (i > 0 ? marks[i - 1].at_ms : 0),
    slowest: false,
  }));
  const waited = steps.filter((step) => step.name !== BACKGROUND_MARK);
  if (waited.length > 0) {
    waited.reduce((a, b) => (b.took_ms > a.took_ms ? b : a)).slowest = true;
  }
  return steps;
}

/** Plain text, so it can be pasted into any chat. */
export function bootText(report: BootReport, userAgent: string): string {
  return [
    `Kensaku ${report.version} startup`,
    `files: ${report.files}, folders: ${report.folders}, semantic units: ${report.semantic_units}`,
    ...bootSteps(report.marks).map(
      (step) =>
        `${step.at_ms} ms (+${step.took_ms}) ${step.name}${step.slowest ? "  <- slowest" : ""}`,
    ),
    userAgent,
  ].join("\n");
}
