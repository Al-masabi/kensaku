import { describe, expect, it } from "vitest";
import { BACKGROUND_MARK, bootSteps, bootText } from "./boot";

const marks = [
  { name: "rust entry", at_ms: 300 },
  { name: "metadata loaded", at_ms: 2300 },
  { name: "home shown", at_ms: 2900 },
  { name: BACKGROUND_MARK, at_ms: 60_000 },
];

describe("boot timings", () => {
  it("marks the slowest step the user waited for, not the background scan", () => {
    const steps = bootSteps(marks);
    expect(steps.map((s) => s.took_ms)).toEqual([300, 2000, 600, 57_100]);
    expect(steps.filter((s) => s.slowest).map((s) => s.name)).toEqual(["metadata loaded"]);
  });

  it("handles a launch without milestones", () => {
    expect(bootSteps([])).toEqual([]);
  });

  it("writes the sizes and every step as text", () => {
    const text = bootText({ version: "1.0.20", files: 12, folders: 5, semantic_units: 34, marks }, "UA");
    expect(text).toContain("files: 12, folders: 5, semantic units: 34");
    expect(text).toContain("2300 ms (+2000) metadata loaded  <- slowest");
  });
});
