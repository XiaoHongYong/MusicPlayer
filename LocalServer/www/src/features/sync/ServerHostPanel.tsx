import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useEffect, useRef, useState } from 'react';
import { CheckCircle2, Loader2, Plus, Server, Trash2 } from 'lucide-react';
import { api } from '@/api/client';
import type {
  SyncDevicePresence,
  SyncDeviceRecord,
  SyncHistoryEntry,
  SyncPairingClientInfo,
} from '@/api/types';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { useT } from '@/i18n';
import { cn } from '@/lib/utils';
import { relativeTimeBucket } from './syncUi';

function useRelative() {
  const t = useT();
  return (atMs: number | null | undefined) => {
    const b = relativeTimeBucket(atMs);
    if (b.kind === 'never') return t('Never synced');
    if (b.kind === 'just') return t('Just now');
    if (b.kind === 'min') return t('{n} min ago', { n: b.n });
    if (b.kind === 'hour') return t('{n} h ago', { n: b.n });
    return t('{n} d ago', { n: b.n });
  };
}

function formatWhen(atMs: number) {
  try {
    return new Date(atMs).toLocaleString();
  } catch {
    return String(atMs);
  }
}

function shortId(id: string) {
  if (id.length <= 12) return id;
  return `${id.slice(0, 6)}…${id.slice(-4)}`;
}

function presenceLabel(p: SyncDevicePresence | undefined, t: ReturnType<typeof useT>): string {
  if (p === 'online') return t('Online');
  if (p === 'idle') return t('Idle');
  if (p === 'revoked') return t('Revoked');
  return t('Offline');
}

function PresenceDot({ presence }: { presence?: SyncDevicePresence }) {
  return (
    <span
      className={cn(
        'inline-block h-2 w-2 shrink-0 rounded-full',
        presence === 'online' && 'bg-emerald-500',
        presence === 'idle' && 'bg-amber-400',
        presence === 'revoked' && 'bg-rose-500',
        (!presence || presence === 'offline') && 'bg-muted-foreground/40',
      )}
    />
  );
}

export function ServerHostPanel({
  serverRunning,
  busy,
}: {
  serverRunning: boolean;
  busy: boolean;
}) {
  const t = useT();
  const relative = useRelative();
  const qc = useQueryClient();
  const [addOpen, setAddOpen] = useState(false);
  const [detailDeviceId, setDetailDeviceId] = useState('');
  const [localError, setLocalError] = useState('');

  const devicesQ = useQuery({
    queryKey: ['sync-devices'],
    queryFn: api.syncServerDevices,
    refetchInterval: serverRunning ? 5000 : false,
  });

  const devices = devicesQ.data?.devices ?? [];
  const detailDevice = devices.find((d) => d.device_id === detailDeviceId) ?? null;

  const deleteM = useMutation({
    mutationFn: (deviceId: string) => api.syncServerDeleteDevice(deviceId),
    onSuccess: (_data, deviceId) => {
      if (detailDeviceId === deviceId) setDetailDeviceId('');
      void qc.invalidateQueries({ queryKey: ['sync-devices'] });
      void qc.invalidateQueries({ queryKey: ['sync-history'] });
    },
    onError: (e: Error) => setLocalError(e.message),
  });

  const onDelete = (deviceId: string) => {
    if (!window.confirm(t('Remove this client?'))) return;
    deleteM.mutate(deviceId);
  };

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex items-center gap-2 text-sm">
          <Server
            size={16}
            className={cn(serverRunning ? 'text-emerald-500' : 'text-muted-foreground')}
          />
          <span className="font-medium">
            {serverRunning ? t('Server running') : t('Server offline')}
          </span>
          <PresenceDot presence={serverRunning ? 'online' : 'offline'} />
        </div>
        <Button
          type="button"
          disabled={busy || !serverRunning || addOpen}
          onClick={() => {
            setLocalError('');
            setAddOpen(true);
          }}
        >
          <Plus size={14} />
          <span className="ml-2">{t('Add client')}</span>
        </Button>
      </div>

      {localError ? (
        <p className="rounded-xl border border-rose-500/30 bg-rose-500/5 px-3 py-2 text-sm text-rose-700 dark:text-rose-300">
          {localError}
        </p>
      ) : null}

      <section className="overflow-hidden rounded-2xl border border-border/80">
        <div className="overflow-x-auto">
          <table className="w-full min-w-[36rem] text-left text-sm">
            <thead className="border-b border-border bg-muted/30 text-xs uppercase tracking-wide text-muted-foreground">
              <tr>
                <th className="px-4 py-3 font-medium">{t('Client')}</th>
                <th className="px-4 py-3 font-medium">{t('Client ID')}</th>
                <th className="px-4 py-3 font-medium">{t('Status')}</th>
                <th className="px-4 py-3 font-medium">{t('Last sync')}</th>
                <th className="px-4 py-3 font-medium text-right">{t('Actions')}</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-border">
              {devices.length === 0 ? (
                <tr>
                  <td colSpan={5} className="px-4 py-8 text-center text-muted-foreground">
                    {t('No paired devices yet.')}
                  </td>
                </tr>
              ) : (
                devices.map((d) => (
                  <tr
                    key={d.device_id}
                    className="cursor-pointer transition hover:bg-accent/60"
                    onClick={() => setDetailDeviceId(d.device_id)}
                  >
                    <td className="px-4 py-3">
                      <div className="font-medium">{d.device_name || t('Unknown device')}</div>
                      <div className="text-xs text-muted-foreground">{d.device_type || '—'}</div>
                    </td>
                    <td className="px-4 py-3 font-mono text-xs text-muted-foreground">
                      {shortId(d.device_id)}
                    </td>
                    <td className="px-4 py-3">
                      <span className="inline-flex items-center gap-2">
                        <PresenceDot presence={d.presence} />
                        {presenceLabel(d.presence, t)}
                      </span>
                    </td>
                    <td className="px-4 py-3 text-muted-foreground">
                      {d.last_sync_at ? relative(d.last_sync_at) : t('Never synced')}
                    </td>
                    <td className="px-4 py-3 text-right">
                      <button
                        type="button"
                        className="inline-flex h-8 w-8 items-center justify-center rounded-md text-muted-foreground hover:bg-rose-500/10 hover:text-rose-600"
                        title={t('Delete')}
                        aria-label={t('Delete')}
                        disabled={deleteM.isPending}
                        onClick={(e) => {
                          e.stopPropagation();
                          onDelete(d.device_id);
                        }}
                      >
                        <Trash2 size={15} />
                      </button>
                    </td>
                  </tr>
                ))
              )}
            </tbody>
          </table>
        </div>
      </section>

      <AddClientDialog
        open={addOpen}
        serverRunning={serverRunning}
        onClose={() => setAddOpen(false)}
        onAdded={() => {
          void qc.invalidateQueries({ queryKey: ['sync-devices'] });
          setAddOpen(false);
        }}
      />

      <ClientDetailDialog
        open={!!detailDevice}
        device={detailDevice}
        relative={relative}
        deleting={deleteM.isPending}
        onClose={() => setDetailDeviceId('')}
        onDelete={(id) => onDelete(id)}
      />
    </div>
  );
}

function AddClientDialog({
  open,
  serverRunning,
  onClose,
  onAdded,
}: {
  open: boolean;
  serverRunning: boolean;
  onClose: () => void;
  onAdded: () => void;
}) {
  const t = useT();
  const [passcode, setPasscode] = useState('');
  const [pairingId, setPairingId] = useState('');
  const [error, setError] = useState('');
  const [started, setStarted] = useState(false);
  const createRequested = useRef(false);

  const createM = useMutation({
    mutationFn: () => api.syncServerCreatePairing(),
    onSuccess: (data) => {
      setPasscode(data.passcode);
      setPairingId(data.pairing_id);
      setStarted(true);
      setError('');
    },
    onError: (e: Error) => setError(e.message),
  });

  const pairingQ = useQuery({
    queryKey: ['sync-server-pairing', pairingId],
    queryFn: api.syncServerPairingStatus,
    enabled: open && serverRunning && started,
    refetchInterval: 1200,
  });

  const state = pairingQ.data?.state ?? (started ? 'pending' : 'idle');
  const verified = state === 'pending_approval' || state === 'approved' || state === 'completed';
  const client: SyncPairingClientInfo | null = pairingQ.data?.client ?? null;
  const displayPasscode = pairingQ.data?.passcode || passcode;

  const approveM = useMutation({
    mutationFn: () => api.syncServerApprove(),
    onSuccess: () => onAdded(),
    onError: (e: Error) => setError(e.message),
  });

  const rejectM = useMutation({
    mutationFn: () => api.syncServerReject(),
    onSuccess: () => closeAll(),
    onError: (e: Error) => setError(e.message),
  });

  const closeAll = () => {
    if (started || createRequested.current) {
      void api.syncServerCancelPairing().catch(() => undefined);
    }
    createRequested.current = false;
    setPasscode('');
    setPairingId('');
    setStarted(false);
    setError('');
    onClose();
  };

  useEffect(() => {
    if (!open) {
      createRequested.current = false;
      setPasscode('');
      setPairingId('');
      setStarted(false);
      setError('');
      return;
    }
    if (!serverRunning || createRequested.current) return;
    createRequested.current = true;
    createM.mutate();
    // 仅在打开对话框时创建配对
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, serverRunning]);

  return (
    <Dialog open={open} title={t('Add client')} onClose={closeAll} className="max-w-md">
      <div className="space-y-4">
        {!verified ? (
          <>
            <p className="text-sm text-muted-foreground">
              {t('Enter this passcode on the client device to join.')}
            </p>
            <div className="rounded-xl border border-dashed border-primary/40 bg-primary/5 px-4 py-6 text-center">
              {createM.isPending && !displayPasscode ? (
                <Loader2 className="mx-auto animate-spin text-muted-foreground" size={20} />
              ) : (
                <>
                  <p className="text-xs text-muted-foreground">{t('Passcode')}</p>
                  <p className="mt-2 font-mono text-4xl tracking-[0.35em] text-foreground">
                    {displayPasscode || '······'}
                  </p>
                  <p className="mt-3 inline-flex items-center gap-2 text-sm text-muted-foreground">
                    <Loader2 size={14} className="animate-spin" />
                    {t('Waiting for the client to verify…')}
                  </p>
                </>
              )}
            </div>
          </>
        ) : (
          <>
            <div className="flex items-center gap-2 text-sm font-medium text-emerald-600 dark:text-emerald-400">
              <CheckCircle2 size={16} />
              {t('Verified')}
            </div>
            <dl className="space-y-2 rounded-xl border border-border/80 bg-muted/20 px-4 py-3 text-sm">
              <div className="flex justify-between gap-3">
                <dt className="text-muted-foreground">{t('Name')}</dt>
                <dd className="font-medium">{client?.device_name || t('Unknown device')}</dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-muted-foreground">{t('Client ID')}</dt>
                <dd className="font-mono text-xs">{client?.device_id ? shortId(client.device_id) : '—'}</dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-muted-foreground">{t('Type')}</dt>
                <dd>{client?.device_type || '—'}</dd>
              </div>
            </dl>
            <div className="flex flex-wrap justify-end gap-2">
              <Button
                type="button"
                variant="outline"
                disabled={rejectM.isPending || approveM.isPending}
                onClick={() => rejectM.mutate()}
              >
                {t('Reject')}
              </Button>
              <Button
                type="button"
                disabled={approveM.isPending || rejectM.isPending}
                onClick={() => approveM.mutate()}
              >
                {approveM.isPending ? <Loader2 size={14} className="animate-spin" /> : null}
                <span className={approveM.isPending ? 'ml-2' : ''}>{t('Add')}</span>
              </Button>
            </div>
          </>
        )}
        {error ? <p className="text-sm text-rose-600 dark:text-rose-400">{error}</p> : null}
      </div>
    </Dialog>
  );
}

function ClientDetailDialog({
  open,
  device,
  relative,
  deleting,
  onClose,
  onDelete,
}: {
  open: boolean;
  device: SyncDeviceRecord | null;
  relative: (at: number | null | undefined) => string;
  deleting: boolean;
  onClose: () => void;
  onDelete: (deviceId: string) => void;
}) {
  const t = useT();
  const historyQ = useQuery({
    queryKey: ['sync-history', device?.device_id],
    queryFn: () => api.syncServerHistory(device!.device_id),
    enabled: open && !!device?.device_id,
    refetchInterval: 8000,
    retry: 1,
  });
  const history = (historyQ.data?.entries ?? []).slice().reverse();

  if (!device) return null;

  return (
    <Dialog
      open={open}
      title={device.device_name || t('Client')}
      onClose={onClose}
      className="max-w-lg"
    >
      <div className="space-y-5">
        <dl className="grid gap-2 text-sm sm:grid-cols-2">
          <InfoRow label={t('Client ID')} value={device.device_id} mono />
          <InfoRow label={t('Status')} value={presenceLabel(device.presence, t)} />
          <InfoRow label={t('Type')} value={device.device_type || '—'} />
          <InfoRow
            label={t('Last sync')}
            value={device.last_sync_at ? relative(device.last_sync_at) : t('Never synced')}
          />
          <InfoRow
            label={t('Last seen')}
            value={device.last_seen_at ? relative(device.last_seen_at) : '—'}
          />
          <InfoRow
            label={t('Paired on')}
            value={device.paired_at ? formatWhen(device.paired_at) : '—'}
          />
        </dl>

        <section>
          <h3 className="text-sm font-medium">{t('Sync history (60 days)')}</h3>
          {historyQ.isLoading ? (
            <p className="mt-2 text-sm text-muted-foreground">{t('Loading sync history…')}</p>
          ) : history.length === 0 ? (
            <p className="mt-2 text-sm text-muted-foreground">{t('No history yet')}</p>
          ) : (
            <ul className="mt-2 max-h-48 divide-y divide-border overflow-auto rounded-xl border border-border/80">
              {history.map((e: SyncHistoryEntry, i) => (
                <li key={`${e.at}-${i}`} className="flex items-start justify-between gap-3 px-3 py-2 text-sm">
                  <div>
                    <p className="font-medium">
                      {e.kind === 'paired' ? t('Joined') : t('Library sync')}
                    </p>
                    <p className="text-xs text-muted-foreground">{formatWhen(e.at)}</p>
                  </div>
                  <p className="shrink-0 text-muted-foreground">
                    {e.kind === 'sync' ? t('{n} songs', { n: e.tracks ?? 0 }) : ''}
                  </p>
                </li>
              ))}
            </ul>
          )}
        </section>

        <div className="flex justify-end">
          <Button
            type="button"
            variant="outline"
            className="text-rose-600 hover:bg-rose-500/10 hover:text-rose-700"
            disabled={deleting}
            onClick={() => onDelete(device.device_id)}
          >
            <Trash2 size={14} />
            <span className="ml-2">{t('Delete')}</span>
          </Button>
        </div>
      </div>
    </Dialog>
  );
}

function InfoRow({
  label,
  value,
  mono,
}: {
  label: string;
  value: string;
  mono?: boolean;
}) {
  return (
    <div className="rounded-lg border border-border/60 px-3 py-2">
      <dt className="text-xs text-muted-foreground">{label}</dt>
      <dd className={cn('mt-0.5 break-all', mono && 'font-mono text-xs')}>{value}</dd>
    </div>
  );
}
