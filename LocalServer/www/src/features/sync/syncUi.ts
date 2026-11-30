import type { SyncOnceSummary } from '@/api/types';

export type SyncProgressStep = 'idle' | 'connecting' | 'syncing' | 'done' | 'error';

export function formatSyncSummaryText(summary: SyncOnceSummary | null | undefined): {
  pulled: number;
  seq: number;
  latest: number;
} {
  return {
    pulled: summary?.pulled ?? 0,
    seq: summary?.last_applied ?? summary?.latest_sequence ?? 0,
    latest: summary?.latest_sequence ?? 0,
  };
}

export function relativeTimeBucket(atMs: number | null | undefined, nowMs = Date.now()): {
  kind: 'never' | 'just' | 'min' | 'hour' | 'day';
  n: number;
} {
  if (!atMs || atMs <= 0) return { kind: 'never', n: 0 };
  const delta = Math.max(0, nowMs - atMs);
  const sec = Math.floor(delta / 1000);
  if (sec < 45) return { kind: 'just', n: 0 };
  const min = Math.floor(sec / 60);
  if (min < 60) return { kind: 'min', n: min };
  const hr = Math.floor(min / 60);
  if (hr < 24) return { kind: 'hour', n: hr };
  return { kind: 'day', n: Math.floor(hr / 24) };
}
