import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useEffect, useMemo, useRef, useState } from 'react';
import {
  CheckCircle2,
  Circle,
  Link2,
  Loader2,
  RefreshCw,
  Server,
  Settings,
  Smartphone,
  Unplug,
} from 'lucide-react';
import { api } from '@/api/client';
import type { SyncOnceSummary, SyncServerCandidate } from '@/api/types';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { useT } from '@/i18n';
import { cn } from '@/lib/utils';
import { formatSyncSummaryText, relativeTimeBucket, type SyncProgressStep } from './syncUi';
import { ServerHostPanel } from './ServerHostPanel';

type SyncRole = 'server' | 'client';
type PageTab = 'main' | 'settings';

function useSyncCopy() {
  const t = useT();
  const relative = (atMs: number | null | undefined) => {
    const b = relativeTimeBucket(atMs);
    if (b.kind === 'never') return t('Never synced');
    if (b.kind === 'just') return t('Just now');
    if (b.kind === 'min') return t('{n} min ago', { n: b.n });
    if (b.kind === 'hour') return t('{n} h ago', { n: b.n });
    return t('{n} d ago', { n: b.n });
  };
  const summaryLine = (summary: SyncOnceSummary | null | undefined) => {
    const s = formatSyncSummaryText(summary);
    return t('Pulled {n} changes · sequence {seq}', { n: s.pulled, seq: s.seq });
  };
  return { t, relative, summaryLine };
}

function candidateId(c: SyncServerCandidate): string {
  return c.txt?.sid ?? c.server_id ?? '';
}

function candidateHost(c: SyncServerCandidate): string {
  const addr = c.addresses?.[0] ?? '';
  return addr ? `${addr}:${c.port}` : String(c.port ?? '');
}

function StepDot({
  state,
}: {
  state: 'done' | 'active' | 'todo';
}) {
  if (state === 'done') {
    return <CheckCircle2 size={16} className="text-emerald-500" />;
  }
  if (state === 'active') {
    return <Loader2 size={16} className="animate-spin text-primary" />;
  }
  return <Circle size={16} className="text-muted-foreground/50" />;
}

export function SyncJoinPage() {
  const { t, relative, summaryLine } = useSyncCopy();
  const qc = useQueryClient();
  const [tab, setTab] = useState<PageTab>('main');
  const [selectedId, setSelectedId] = useState('');
  const [passcode, setPasscode] = useState('');
  const [manualHost, setManualHost] = useState('');
  const [manualPort, setManualPort] = useState('18443');
  const [message, setMessage] = useState('');
  const [candidates, setCandidates] = useState<SyncServerCandidate[]>([]);
  const [localSummary, setLocalSummary] = useState<SyncOnceSummary | null>(null);
  const [localSyncAt, setLocalSyncAt] = useState<number | null>(null);
  const [progressStep, setProgressStep] = useState<SyncProgressStep>('idle');
  const autoSyncDone = useRef(false);
  const syncStartedAt = useRef(0);

  const statusQ = useQuery({
    queryKey: ['sync-status'],
    queryFn: api.syncStatus,
    refetchInterval: (q) => (q.state.data?.syncing ? 1000 : 4000),
    retry: false,
  });

  const role = (statusQ.data?.role ?? null) as SyncRole | null;
  const serverRunning = !!statusQ.data?.server_running;
  const syncAvailable = !statusQ.isError && statusQ.data?.available !== false;
  const needsOnboarding = statusQ.isSuccess && role == null;
  const syncingRemote = !!statusQ.data?.syncing;

  const pairingQ = useQuery({
    queryKey: ['sync-pairing'],
    queryFn: api.syncClientPairing,
    enabled: role === 'client' && syncAvailable,
    refetchInterval: 8000,
    retry: false,
  });

  const pairedServerId = pairingQ.data?.server_id ?? '';
  const pairedServerName = pairingQ.data?.server_name || pairedServerId;
  const isPaired = pairedServerId.length > 0;

  const lastSyncAt = localSyncAt ?? statusQ.data?.last_sync?.at ?? null;
  const lastSummary = localSummary ?? statusQ.data?.last_sync?.summary ?? null;

  const invalidateStatus = () => {
    void qc.invalidateQueries({ queryKey: ['sync-status'] });
    void qc.invalidateQueries({ queryKey: ['sync-devices'] });
    void qc.invalidateQueries({ queryKey: ['sync-pairing'] });
  };

  const applySummary = (summary: SyncOnceSummary) => {
    setLocalSummary(summary);
    setLocalSyncAt(Date.now());
    setProgressStep('done');
    setMessage(summaryLine(summary));
    void qc.invalidateQueries({ queryKey: ['library'] });
    void qc.invalidateQueries({ queryKey: ['snapshot'] });
  };

  const setRoleM = useMutation({
    mutationFn: (next: SyncRole) => api.syncSettings(next),
    onSuccess: (data) => {
      setMessage(
        data.role === 'server'
          ? t('Now hosting as a sync server')
          : t('Now joining as a sync client'),
      );
      setTab('main');
      autoSyncDone.current = false;
      invalidateStatus();
    },
    onError: (e: Error) => setMessage(e.message),
  });

  const discoverM = useMutation({
    mutationFn: () => api.syncClientDiscover(4000),
    onSuccess: (data) => {
      setCandidates(data.candidates ?? []);
      const first = data.candidates?.[0];
      if (first && !selectedId) {
        setSelectedId(candidateId(first));
      }
      setMessage(
        (data.candidates?.length ?? 0) > 0
          ? t('Found {n} server(s)', { n: data.candidates.length })
          : t('No servers found on the LAN'),
      );
    },
    onError: (e: Error) => setMessage(e.message),
  });

  const manualM = useMutation({
    mutationFn: () =>
      api.syncClientManual(manualHost.trim(), Number.parseInt(manualPort, 10) || 18443),
    onSuccess: (data) => {
      const c = data.candidate;
      if (c) {
        setCandidates((prev) => {
          const id = candidateId(c);
          const rest = prev.filter((x) => candidateId(x) !== id);
          return [c, ...rest];
        });
        setSelectedId(candidateId(c));
        setMessage(t('Server added'));
      }
    },
    onError: (e: Error) => setMessage(e.message),
  });

  const pairM = useMutation({
    mutationFn: () => api.syncClientPair(selectedId, passcode.trim()),
    onSuccess: () => {
      setMessage(t('Paired successfully. Sync will start automatically.'));
      autoSyncDone.current = false;
      invalidateStatus();
    },
    onError: (e: Error) => setMessage(e.message),
  });

  const runSync = async (): Promise<SyncOnceSummary> => {
    setProgressStep('connecting');
    syncStartedAt.current = Date.now();
    const timer = window.setTimeout(() => setProgressStep('syncing'), 400);
    try {
      const summary = await api.syncClientSync();
      applySummary(summary);
      return summary;
    } finally {
      window.clearTimeout(timer);
    }
  };

  const syncM = useMutation({
    mutationFn: runSync,
    onError: (e: Error) => {
      setProgressStep('error');
      setMessage(e.message);
    },
  });

  const unpairM = useMutation({
    mutationFn: () => api.syncClientUnpair(),
    onSuccess: () => {
      setMessage(t('Unpaired'));
      setLocalSummary(null);
      setLocalSyncAt(null);
      setProgressStep('idle');
      invalidateStatus();
    },
    onError: (e: Error) => setMessage(e.message),
  });

  // 已配对客户端：进入页面 / 恢复配对后自动后台同步
  useEffect(() => {
    if (role !== 'client' || !syncAvailable || !isPaired || autoSyncDone.current) {
      return;
    }
    if (syncM.isPending || syncingRemote) {
      return;
    }
    autoSyncDone.current = true;
    void runSync().catch((e: Error) => {
      if (e.message) setMessage(e.message);
      setProgressStep('error');
    });
  }, [role, syncAvailable, isPaired, syncingRemote, syncM.isPending]);

  useEffect(() => {
    if (role === 'client' && !isPaired && candidates.length === 0 && !discoverM.isPending) {
      discoverM.mutate();
    }
    // 仅首次进入客户端且未配对时自动发现
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [role, isPaired]);

  const busy = useMemo(
    () =>
      setRoleM.isPending ||
      discoverM.isPending ||
      manualM.isPending ||
      pairM.isPending ||
      syncM.isPending ||
      syncingRemote,
    [
      setRoleM.isPending,
      discoverM.isPending,
      manualM.isPending,
      pairM.isPending,
      syncM.isPending,
      syncingRemote,
    ],
  );

  const activeProgress: SyncProgressStep =
    syncM.isPending || syncingRemote
      ? progressStep === 'idle' || progressStep === 'done' || progressStep === 'error'
        ? 'connecting'
        : progressStep
      : progressStep;

  if (statusQ.isLoading) {
    return <div className="p-6 text-sm text-muted-foreground">{t('Loading library…')}</div>;
  }

  if (!syncAvailable && statusQ.isError) {
    return (
      <div className="space-y-4 p-6">
        <h1 className="text-2xl font-semibold tracking-tight">{t('Sync')}</h1>
        <p className="text-sm text-muted-foreground">{t('LAN Sync is not available in this build.')}</p>
      </div>
    );
  }

  if (needsOnboarding) {
    return (
      <div className="mx-auto max-w-2xl space-y-8 p-6">
        <div>
          <h1 className="text-3xl font-semibold tracking-tight">{t('Sync')}</h1>
          <p className="mt-2 max-w-lg text-sm leading-relaxed text-muted-foreground">
            {t('Choose how this computer should use LAN Sync. You can change this later in Settings.')}
          </p>
        </div>
        {message ? (
          <p className="rounded-lg border border-border/80 bg-muted/30 px-3 py-2 text-sm">{message}</p>
        ) : null}
        <div className="grid gap-4 sm:grid-cols-2">
          <button
            type="button"
            disabled={busy}
            onClick={() => setRoleM.mutate('server')}
            className="group flex flex-col items-start gap-3 rounded-2xl border border-border/80 bg-gradient-to-br from-background to-muted/40 px-5 py-6 text-left transition hover:border-primary/40 hover:shadow-sm disabled:opacity-50"
          >
            <Server size={24} className="text-muted-foreground transition group-hover:text-primary" />
            <span className="text-lg font-medium">{t('As server')}</span>
            <span className="text-sm leading-relaxed text-muted-foreground">
              {t('Share this library so phones and other devices can join.')}
            </span>
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={() => setRoleM.mutate('client')}
            className="group flex flex-col items-start gap-3 rounded-2xl border border-border/80 bg-gradient-to-br from-background to-muted/40 px-5 py-6 text-left transition hover:border-primary/40 hover:shadow-sm disabled:opacity-50"
          >
            <Smartphone size={24} className="text-muted-foreground transition group-hover:text-primary" />
            <span className="text-lg font-medium">{t('As client')}</span>
            <span className="text-sm leading-relaxed text-muted-foreground">
              {t('Join another computer that is hosting LAN Sync.')}
            </span>
          </button>
        </div>
      </div>
    );
  }

  const tabs: { id: PageTab; label: string }[] = [
    { id: 'main', label: role === 'server' ? t('Server') : t('This device') },
    { id: 'settings', label: t('Settings') },
  ];

  return (
    <div className="mx-auto max-w-3xl space-y-6 p-6">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <h1 className="text-3xl font-semibold tracking-tight">{t('Sync')}</h1>
          <p className="mt-1 text-sm text-muted-foreground">
            {role === 'server'
              ? t('Manage clients that sync with this library on the LAN.')
              : t('Keep this library in sync with another computer on the LAN.')}
          </p>
        </div>
        {(syncM.isPending || syncingRemote) && (
          <div className="inline-flex items-center gap-2 rounded-full border border-primary/30 bg-primary/5 px-3 py-1 text-xs font-medium text-primary">
            <Loader2 size={12} className="animate-spin" />
            {t('Syncing in background')}
          </div>
        )}
      </div>

      <div className="flex gap-1 border-b border-border" role="tablist" aria-label={t('Sync')}>
        {tabs.map((item) => {
          const selected = tab === item.id;
          return (
            <button
              key={item.id}
              type="button"
              role="tab"
              aria-selected={selected}
              className={cn(
                '-mb-px inline-flex items-center gap-1.5 border-b-2 px-3 py-2.5 text-sm font-medium transition',
                selected
                  ? 'border-primary text-foreground'
                  : 'border-transparent text-muted-foreground hover:border-border hover:text-foreground',
              )}
              onClick={() => setTab(item.id)}
            >
              {item.id === 'settings' ? <Settings size={14} /> : null}
              {item.label}
            </button>
          );
        })}
      </div>

      {message && role !== 'server' ? (
        <p
          className={cn(
            'rounded-xl border px-3 py-2 text-sm',
            progressStep === 'error'
              ? 'border-rose-500/30 bg-rose-500/5 text-rose-700 dark:text-rose-300'
              : 'border-border/80 bg-muted/30',
          )}
        >
          {message}
        </p>
      ) : null}

      {tab === 'settings' ? (
        <section className="space-y-4 rounded-2xl border border-border/80 p-5">
          <p className="text-sm text-muted-foreground">
            {t('Current role: {role}', {
              role: role === 'server' ? t('As server') : t('As client'),
            })}
          </p>
          <p className="text-sm text-muted-foreground">
            {t('Server starts automatically on launch. Client syncs automatically when possible.')}
          </p>
          <div className="flex flex-wrap gap-2">
            <Button
              type="button"
              variant={role === 'server' ? 'default' : 'outline'}
              disabled={busy || role === 'server'}
              onClick={() => setRoleM.mutate('server')}
            >
              <Server size={14} />
              <span className="ml-2">{t('Switch to server')}</span>
            </Button>
            <Button
              type="button"
              variant={role === 'client' ? 'default' : 'outline'}
              disabled={busy || role === 'client'}
              onClick={() => setRoleM.mutate('client')}
            >
              <Smartphone size={14} />
              <span className="ml-2">{t('Switch to client')}</span>
            </Button>
          </div>
        </section>
      ) : role === 'server' ? (
        <ServerHostPanel serverRunning={serverRunning} busy={busy} />
      ) : (
        <div className="space-y-5">
          {isPaired ? (
            <>
              <section className="rounded-2xl border border-border/80 bg-gradient-to-br from-muted/20 to-transparent p-5">
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div className="min-w-0">
                    <p className="text-xs font-medium uppercase tracking-wide text-muted-foreground">
                      {t('Paired with')}
                    </p>
                    <p className="mt-1 truncate text-xl font-semibold">{pairedServerName}</p>
                    <p className="mt-1 text-sm text-muted-foreground">
                      {relative(lastSyncAt)}
                      {lastSummary ? ` · ${summaryLine(lastSummary)}` : ''}
                    </p>
                  </div>
                  <div className="flex flex-wrap gap-2">
                    <Button
                      type="button"
                      disabled={busy}
                      onClick={() => {
                        autoSyncDone.current = true;
                        syncM.mutate();
                      }}
                    >
                      {syncM.isPending || syncingRemote ? (
                        <Loader2 size={14} className="animate-spin" />
                      ) : (
                        <RefreshCw size={14} />
                      )}
                      <span className="ml-2">{t('Sync now')}</span>
                    </Button>
                    <Button
                      type="button"
                      variant="ghost"
                      disabled={busy}
                      onClick={() => {
                        if (!window.confirm(t('Unpair from this server?'))) return;
                        unpairM.mutate();
                      }}
                    >
                      <Unplug size={14} />
                      <span className="ml-2">{t('Unpair')}</span>
                    </Button>
                  </div>
                </div>
              </section>

              <section className="rounded-2xl border border-border/80 p-5">
                <h2 className="text-base font-medium">{t('Sync progress')}</h2>
                <ol className="mt-4 space-y-3">
                  {(
                    [
                      { id: 'connecting' as const, label: t('Connecting to server') },
                      { id: 'syncing' as const, label: t('Syncing library') },
                      { id: 'done' as const, label: t('Sync complete') },
                    ] as const
                  ).map((step) => {
                    const order = ['connecting', 'syncing', 'done'] as SyncProgressStep[];
                    const currentIdx = Math.max(0, order.indexOf(activeProgress));
                    const stepIdx = order.indexOf(step.id);
                    let state: 'done' | 'active' | 'todo' = 'todo';
                    if (activeProgress === 'done') {
                      state = 'done';
                    } else if (activeProgress === 'idle') {
                      state = 'todo';
                    } else if (activeProgress === 'error') {
                      state = stepIdx === 0 ? 'active' : 'todo';
                    } else if (stepIdx < currentIdx) {
                      state = 'done';
                    } else if (stepIdx === currentIdx) {
                      state = 'active';
                    }
                    return (
                      <li key={step.id} className="flex items-center gap-3 text-sm">
                        <StepDot state={state} />
                        <span className={cn(state === 'todo' && 'text-muted-foreground')}>{step.label}</span>
                      </li>
                    );
                  })}
                </ol>
                {lastSummary && (activeProgress === 'done' || activeProgress === 'idle') ? (
                  <div className="mt-4 rounded-xl bg-muted/40 px-4 py-3 text-sm">
                    <p className="font-medium">{t('Last sync result')}</p>
                    <p className="mt-1 text-muted-foreground">{summaryLine(lastSummary)}</p>
                    <p className="mt-1 text-xs text-muted-foreground">
                      {t('Latest sequence')}: {lastSummary.latest_sequence ?? '—'} · {t('Applied')}:{' '}
                      {lastSummary.last_applied ?? '—'}
                    </p>
                  </div>
                ) : null}
              </section>
            </>
          ) : (
            <section className="space-y-5 rounded-2xl border border-border/80 p-5">
              <div>
                <h2 className="text-base font-medium">{t('Join a computer')}</h2>
                <p className="mt-1 text-sm text-muted-foreground">
                  {t('Discover a host, enter the passcode shown there, then pair.')}
                </p>
              </div>

              <ol className="grid gap-2 text-sm sm:grid-cols-3">
                {[t('Discover'), t('Enter passcode'), t('Pair')].map((label, i) => (
                  <li
                    key={label}
                    className="rounded-xl border border-border/70 bg-muted/20 px-3 py-2 text-muted-foreground"
                  >
                    <span className="mr-2 font-mono text-xs text-foreground/70">{i + 1}</span>
                    {label}
                  </li>
                ))}
              </ol>

              <div className="flex flex-wrap gap-2">
                <Button type="button" disabled={busy} onClick={() => discoverM.mutate()}>
                  <RefreshCw size={14} className={cn(discoverM.isPending && 'animate-spin')} />
                  <span className="ml-2">{t('Discover on LAN')}</span>
                </Button>
                <Button
                  type="button"
                  disabled={busy || !selectedId || passcode.trim().length < 6 || pairM.isPending}
                  onClick={() => pairM.mutate()}
                >
                  {pairM.isPending ? <Loader2 size={14} className="animate-spin" /> : <Link2 size={14} />}
                  <span className="ml-2">
                    {pairM.isPending ? t('Waiting for approval…') : t('Pair')}
                  </span>
                </Button>
              </div>

              {candidates.length > 0 ? (
                <ul className="divide-y divide-border overflow-hidden rounded-xl border border-border/80">
                  {candidates.map((c) => {
                    const id = candidateId(c);
                    return (
                      <li key={id || candidateHost(c)}>
                        <button
                          type="button"
                          className={cn(
                            'flex w-full items-start gap-3 px-4 py-3 text-left text-sm transition hover:bg-accent',
                            selectedId === id && 'bg-accent',
                          )}
                          onClick={() => setSelectedId(id)}
                        >
                          <Server size={16} className="mt-0.5 shrink-0 text-muted-foreground" />
                          <span className="min-w-0 flex-1">
                            <span className="block font-medium">{c.instance_name || id}</span>
                            <span className="block text-muted-foreground">{candidateHost(c)}</span>
                          </span>
                          {selectedId === id ? (
                            <span className="text-xs text-primary">{t('Selected')}</span>
                          ) : null}
                        </button>
                      </li>
                    );
                  })}
                </ul>
              ) : (
                <p className="text-sm text-muted-foreground">
                  {discoverM.isPending
                    ? t('Searching the LAN…')
                    : t('No candidates yet. Discover or add a host.')}
                </p>
              )}

              <div className="grid max-w-xl gap-2 sm:grid-cols-[1fr_100px_auto]">
                <Input
                  placeholder={t('Host IP or name')}
                  value={manualHost}
                  onChange={(e) => setManualHost(e.target.value)}
                />
                <Input
                  placeholder={t('Port')}
                  value={manualPort}
                  onChange={(e) => setManualPort(e.target.value)}
                />
                <Button
                  type="button"
                  variant="outline"
                  disabled={busy || !manualHost.trim()}
                  onClick={() => manualM.mutate()}
                >
                  {t('Add')}
                </Button>
              </div>

              <div className="max-w-xs">
                <label className="mb-1 block text-xs text-muted-foreground">
                  {t('Passcode from the other computer')}
                </label>
                <Input
                  inputMode="numeric"
                  maxLength={6}
                  placeholder="123456"
                  className="font-mono text-lg tracking-[0.3em]"
                  value={passcode}
                  onChange={(e) => setPasscode(e.target.value.replace(/\D/g, '').slice(0, 6))}
                />
              </div>
            </section>
          )}
        </div>
      )}
    </div>
  );
}
