import { projectName, type Ranked, type UsageRecord } from "./types";

export const projectPeriods = { today: "今天", week: "近 7 天", month: "近 30 天" };
export type ProjectPeriod = keyof typeof projectPeriods;
export const modelRanks = {
  tokens: "Token 用量",
  requests: "有效轮次",
  averageTurnSeconds: "平均轮次耗时",
  cacheHitRate: "缓存命中率",
};
export type ModelRank = keyof typeof modelRanks;

export function rankModels(models: Ranked[], rank: ModelRank) {
  return [...models].sort((a, b) => (b[rank] ?? -1) - (a[rank] ?? -1));
}

// The reader groups by local calendar dates, including the day of the snapshot.
export function recordsInRange(records: UsageRecord[], days: number, observedAt: string) {
  const end = Date.parse(observedAt);
  const start = new Date(end);
  start.setDate(start.getDate() - days + 1);
  start.setHours(0, 0, 0, 0);
  const from = start.getTime();
  return records.filter((record) => {
    const time = Date.parse(record.date);
    return time >= from && time <= end;
  });
}

export function projectRecordsFor(
  records: UsageRecord[],
  path: string,
  period: ProjectPeriod,
  observedAt: string,
) {
  const days = { today: 1, week: 7, month: 30 }[period];
  return recordsInRange(records.filter((r) => r.project === path), days, observedAt);
}

// Keep short labels where possible and show the shortest distinct suffix for namesakes.
export function projectLabels(paths: string[]) {
  const groups = new Map<string, string[]>();
  const labels = new Map<string, string>();
  for (const path of new Set(paths)) {
    const name = projectName(path) || "未归属路径";
    const group = groups.get(name) ?? [];
    group.push(path);
    groups.set(name, group);
  }
  for (const [name, group] of groups) {
    if (group.length === 1) {
      labels.set(group[0]!, name);
      continue;
    }
    const components = group.map((p) => p.split(/[\\/]/).filter(Boolean));
    const max = Math.max(...components.map((parts) => parts.length));
    for (let n = 2; n <= max; n++) {
      const suffixes = components.map((parts) => parts.slice(-n).join(" / "));
      if (new Set(suffixes).size === group.length) {
        group.forEach((path, i) => labels.set(path, suffixes[i] || name));
        break;
      }
    }
    for (const path of group) if (!labels.has(path)) labels.set(path, path || name);
  }
  return labels;
}

export const historyPageSize = 50;
export function lastHistoryPage(count: number) {
  return Math.max(1, Math.ceil(count / historyPageSize));
}

// The reader emits UTC hour buckets with activity. Do not turn gaps into zeroes.
export function hourlySlots(rows: { date: string; tokens: number }[], observedAt: string) {
  if (!rows.length) return [];
  const hour = 3_600_000;
  const bucket = (date: string) => Math.floor(Date.parse(date) / hour);
  const last = bucket(observedAt);
  if (!Number.isFinite(last)) return [];
  const recorded = new Map(rows.map(r => [bucket(r.date), r.tokens]));
  // A rolling 24 h window can include parts of the oldest and newest hours.
  const length = recorded.has(last - 24) ? 25 : 24;
  return Array.from({ length }, (_, index) => {
    const slot = last - length + 1 + index;
    return { date: new Date(slot * hour).toISOString(), tokens: recorded.get(slot) ?? null };
  });
}
