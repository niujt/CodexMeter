import { describe, expect, it } from "vitest";
import { hourlySlots, lastHistoryPage, projectLabels, projectRecordsFor, rankModels, recordsInRange } from "./dashboard";
import type { Ranked } from "./types";

describe("dashboard details", () => {
  const at = (day: number, hour = 0) => new Date(2026, 2, day, hour).toISOString();
  const now = at(9, 12);
  const rows = [at(9, 13), at(9), at(3), at(2, 23), at(-20), at(-21, 23)].map(
    (date, i) => ({ date, tokens: i + 1, project: "app", model: "x" }),
  );
  rows.push({ date: at(9, 8), tokens: 99, project: "other", model: "x" });

  it("matches the reader's local calendar boundaries and excludes other projects and future hours", () => {
    expect(projectRecordsFor(rows, "app", "today", now).map(r => r.tokens)).toEqual([2]);
    expect(projectRecordsFor(rows, "app", "week", now).map(r => r.tokens)).toEqual([2, 3]);
    expect(projectRecordsFor(rows, "app", "month", now).map(r => r.tokens)).toEqual([2, 3, 4, 5]);
    expect(recordsInRange(rows, 7, now).map(r => r.tokens)).toEqual([2, 3, 99]);
  });
  it("distinguishes projects even if the parent folder is the same", () => {
    const paths = ["C:\\Team\\src\\Atlas", "D:\\Tools\\src\\Atlas", "C:\\Orion", ""];
    const labels = projectLabels([...paths, paths[0]!]);
    expect(labels.get(paths[0]!)).toBe("Team / src / Atlas");
    expect(labels.get(paths[1]!)).toBe("Tools / src / Atlas");
    expect(labels.get(paths[2]!)).toBe("Orion");
    expect(labels.get("")).toBe("未归属路径");
  });
  it("keeps a valid page after result counts shrink", () => {
    expect([127, 100, 51, 50, 6, 0].map(lastHistoryPage)).toEqual([3, 2, 2, 1, 1, 1]);
  });
  it("sorts stably without changing the home ranking and keeps zero ahead of unknown", () => {
    const item: Ranked = {
      name: "a", tokens: 50, requests: 1, sessions: 0, lastActive: null,
      averageTurnSeconds: null, cacheHitRate: null,
    };
    const models = [item, { ...item, name: "b", cacheHitRate: 0 }, { ...item, name: "c", cacheHitRate: 0.5 }];
    expect(rankModels(models, "cacheHitRate").map(m => m.name)).toEqual(["c", "b", "a"]);
    expect(rankModels(models, "tokens").map(m => m.name)).toEqual(["a", "b", "c"]);
    expect(models[0]).toBe(item);
  });
});

it("separates missing hours from recorded zero and keeps partial endpoint buckets", () => {
  const now = "2026-08-31T12:08:00Z";
  const slots = hourlySlots([
    { date: "2026-08-30T12:00:00Z", tokens: 9 },
    { date: "2026-08-31T12:00:00Z", tokens: 0 },
  ], now);
  expect(slots).toHaveLength(25);
  expect(slots[0]?.tokens).toBe(9);
  expect(slots.at(-2)?.tokens).toBeNull();
  expect(slots.at(-1)?.tokens).toBe(0);
  expect(hourlySlots([], now)).toEqual([]);
});
