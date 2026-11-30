import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { deviceInfo } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';
import { AppContext } from '../common/AppContext';
import { LibraryEvents } from '../service/LibraryEvents';
import { browseLanSyncServers } from './OhosMdnsBrowse';
import { SyncApplyService } from './SyncApplyService';
import { SyncFileService } from './SyncFileService';
import { SyncOutboxService } from './SyncOutboxService';
import lansync from 'liblansync.so';

const TAG = 'SyncService';
const UI_STATE_FILE = 'lan-sync-ui.json';

/** mDNS / 手动发现的服务器候选（与 Rust ServerCandidate JSON 对齐）。 */
export interface ServerCandidateView {
  instance_name: string;
  addresses: string[];
  port: number;
  server_id: string;
  product: string;
  fingerprint: string;
}

interface CandidateTxtJson {
  sid?: string;
  product?: string;
  fp?: string;
}

interface CandidateJson {
  instance_name?: string;
  addresses?: string[];
  port?: number;
  server_id?: string;
  txt?: CandidateTxtJson;
}

interface PairingStatusJson {
  server_id?: string;
  server_name?: string;
  last_host?: string;
  last_port?: number;
}

interface SyncSummaryJson {
  latest_sequence?: number;
  last_applied?: number;
  pulled?: number;
  server_time?: number;
}

interface PersistedUiState {
  lastSyncAt?: number;
  lastPulled?: number;
  lastApplied?: number;
  lastSequence?: number;
  autoSyncEnabled?: boolean;
  pairedServerName?: string;
}

export type SyncPhase =
  | 'idle'
  | 'discovering'
  | 'pairing'
  | 'connecting'
  | 'syncing'
  | 'ready'
  | 'error';

export type SyncProgressStep = 'idle' | 'prepare' | 'connecting' | 'syncing' | 'done' | 'error';

export type SyncListener = () => void;

/**
 * 鸿蒙端 LAN Sync 客户端门面。
 * 单例状态可在离开同步页后继续跑；启动时自动同步。
 */
export class SyncService {
  private static instance?: SyncServerFacade;
  static get(): SyncServerFacade {
    if (!SyncService.instance) {
      SyncService.instance = new SyncServerFacade();
    }
    return SyncService.instance;
  }
}

class SyncServerFacade {
  phase: SyncPhase = 'idle';
  progressStep: SyncProgressStep = 'idle';
  progressLabel: string = '';
  lastError: string = '';
  candidates: ServerCandidateView[] = [];
  pairedServerId: string = '';
  pairedServerName: string = '';
  lastSyncSummary: string = '';
  lastSyncAt: number = 0;
  lastPulled: number = 0;
  lastApplied: number = 0;
  lastSequence: number = 0;
  autoSyncEnabled: boolean = true;
  syncInFlight: boolean = false;
  private nativeAvailable: boolean = false;
  private clientInited: boolean = false;
  private applyHandlerReady: boolean = false;
  private listeners: SyncListener[] = [];
  private autoSyncStarted: boolean = false;
  /** 用于作废超时后仍返回的旧 syncOnce 结果。 */
  private syncGeneration: number = 0;

  constructor() {
    try {
      this.nativeAvailable = !!lansync.isReady();
      if (!this.nativeAvailable) {
        this.lastError = lansync.lastError() || 'LAN Sync 原生库以 stub 模式编译（未链接 liblan_sync）';
      }
    } catch (e) {
      this.nativeAvailable = false;
      this.lastError = `加载 liblansync.so 失败: ${e}`;
      Logger.error(TAG, this.lastError);
    }
  }

  isNativeReady(): boolean {
    return this.nativeAvailable;
  }

  ensureReady(): boolean {
    return this.ensureClient();
  }

  subscribe(listener: SyncListener): () => void {
    this.listeners.push(listener);
    return () => {
      const idx = this.listeners.indexOf(listener);
      if (idx >= 0) {
        this.listeners.splice(idx, 1);
      }
    };
  }

  private notify(): void {
    for (let i = 0; i < this.listeners.length; i++) {
      try {
        this.listeners[i]();
      } catch (e) {
        Logger.warn(TAG, `listener: ${e}`);
      }
    }
  }

  private setProgress(step: SyncProgressStep, label: string, phase?: SyncPhase): void {
    this.progressStep = step;
    this.progressLabel = label;
    if (phase) {
      this.phase = phase;
    }
    this.notify();
  }

  private uiStatePath(): string {
    return `${AppContext.get().filesDir}/${UI_STATE_FILE}`;
  }

  private loadUiState(): void {
    try {
      const path = this.uiStatePath();
      if (!fs.accessSync(path)) {
        return;
      }
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      try {
        const stat = fs.statSync(file.fd);
        const buf = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buf);
        const text = new util.TextDecoder('utf-8').decodeToString(new Uint8Array(buf)).trim();
        if (text.length === 0) {
          return;
        }
        const parsed = JSON.parse(text) as PersistedUiState;
        this.lastSyncAt = parsed.lastSyncAt ?? 0;
        this.lastPulled = parsed.lastPulled ?? 0;
        this.lastApplied = parsed.lastApplied ?? 0;
        this.lastSequence = parsed.lastSequence ?? 0;
        this.autoSyncEnabled = parsed.autoSyncEnabled !== false;
        if (parsed.pairedServerName) {
          this.pairedServerName = parsed.pairedServerName;
        }
      } finally {
        fs.closeSync(file);
      }
    } catch (e) {
      Logger.warn(TAG, `loadUiState: ${e}`);
    }
  }

  private saveUiState(): void {
    try {
      const payload: PersistedUiState = {
        lastSyncAt: this.lastSyncAt,
        lastPulled: this.lastPulled,
        lastApplied: this.lastApplied,
        lastSequence: this.lastSequence,
        autoSyncEnabled: this.autoSyncEnabled,
        pairedServerName: this.pairedServerName,
      };
      const text = JSON.stringify(payload);
      const path = this.uiStatePath();
      const encoded: Uint8Array = new util.TextEncoder().encodeInto(text);
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, encoded);
      } finally {
        fs.closeSync(file);
      }
    } catch (e) {
      Logger.warn(TAG, `saveUiState: ${e}`);
    }
  }

  setAutoSyncEnabled(enabled: boolean): void {
    this.autoSyncEnabled = enabled;
    this.saveUiState();
    this.notify();
  }

  /** 组装展示名：系统市场名/型号 + 系统版本，配对时传到服务器。 */
  private buildClientDisplayName(): string {
    try {
      const market = (deviceInfo.marketName || '').trim();
      const model = (deviceInfo.productModel || '').trim();
      const os = (deviceInfo.osFullName || deviceInfo.displayVersion || '').trim();
      const base = market || model || 'HarmonyOS';
      return os ? `${base} (${os})` : base;
    } catch (e) {
      Logger.warn(TAG, `deviceInfo unavailable: ${e}`);
      return 'HarmonyOS';
    }
  }

  /** DevEco / QEMU 模拟器（marketName 常为 emulator）。 */
  private isEmulatorDevice(): boolean {
    try {
      const market = (deviceInfo.marketName || '').toLowerCase();
      const model = (deviceInfo.productModel || '').toLowerCase();
      return market.indexOf('emulator') >= 0
        || model.indexOf('emulator') >= 0
        || market.indexOf('qemu') >= 0
        || model.indexOf('qemu') >= 0;
    } catch (_e) {
      return false;
    }
  }

  private ensureClient(): boolean {
    if (!this.nativeAvailable) {
      return false;
    }
    if (this.clientInited) {
      return true;
    }
    try {
      const filesDir = AppContext.get().filesDir;
      const dataDir = `${filesDir}/lan-sync-client`;
      const displayName = this.buildClientDisplayName();
      const ok = lansync.initClient(dataDir, displayName);
      if (!ok) {
        this.lastError = lansync.lastError() || 'initClient failed';
        Logger.error(TAG, this.lastError);
        return false;
      }
      this.clientInited = true;
      this.lastError = '';
      Logger.info(TAG, `initClient displayName=${displayName}`);
      this.registerApplyHandler();
      this.loadUiState();
      this.restorePairing();
      return true;
    } catch (e) {
      this.lastError = `initClient: ${e}`;
      Logger.error(TAG, this.lastError);
      return false;
    }
  }

  private registerApplyHandler(): void {
    if (this.applyHandlerReady) {
      return;
    }
    try {
      const ok = lansync.setApplyHandler((requestId: number, isSnapshot: boolean, payloadJson: string) => {
        const run = async (): Promise<void> => {
          try {
            const result = isSnapshot
              ? await SyncApplyService.applySnapshotItems(payloadJson)
              : await SyncApplyService.applyChanges(payloadJson);
            lansync.completeApply(requestId, result);
          } catch (e) {
            Logger.error(TAG, `apply handler: ${e}`);
            lansync.completeApply(
              requestId,
              isSnapshot
                ? '{"status":"rejected","code":"exception","message":"apply failed"}'
                : '{"results":[]}'
            );
          }
        };
        void run();
      });
      this.applyHandlerReady = !!ok;
      Logger.info(TAG, `registerApplyHandler ok=${ok}`);
    } catch (e) {
      Logger.error(TAG, `registerApplyHandler: ${e}`);
    }
  }

  private restorePairing(): void {
    try {
      const json = lansync.pairingStatus();
      const parsed = JSON.parse(json) as PairingStatusJson;
      const sid = `${parsed.server_id ?? ''}`;
      if (sid.length > 0) {
        this.pairedServerId = sid;
        this.pairedServerName = `${parsed.server_name ?? this.pairedServerName ?? sid}`;
        this.phase = 'ready';
        Logger.info(TAG, `restore pairing sid=${sid} name=${this.pairedServerName}`);
      }
    } catch (e) {
      Logger.warn(TAG, `restore pairing: ${e}`);
    }
  }

  private parseCandidates(json: string): ServerCandidateView[] {
    try {
      const parsed: CandidateJson[] = JSON.parse(json) as CandidateJson[];
      if (!Array.isArray(parsed)) {
        return [];
      }
      const raw: ServerCandidateView[] = [];
      for (let i = 0; i < parsed.length; i++) {
        const item: CandidateJson = parsed[i];
        const txt: CandidateTxtJson = item.txt ?? {};
        const sid: string = `${txt.sid ?? item.server_id ?? ''}`;
        if (sid.length === 0) {
          continue;
        }
        const addresses: string[] = [];
        const addrs: string[] | undefined = item.addresses;
        if (addrs !== undefined) {
          for (let j = 0; j < addrs.length; j++) {
            addresses.push(addrs[j]);
          }
        }
        raw.push({
          instance_name: `${item.instance_name ?? sid}`,
          addresses,
          port: item.port ?? 18443,
          server_id: sid,
          product: `${txt.product ?? ''}`,
          fingerprint: `${txt.fp ?? ''}`,
        });
      }
      return raw;
    } catch (e) {
      Logger.error(TAG, `parseCandidates: ${e}`);
      return [];
    }
  }

  private applySummary(summary: string): void {
    this.lastSyncSummary = summary || '{}';
    this.lastSyncAt = Date.now();
    try {
      const parsed = JSON.parse(this.lastSyncSummary) as SyncSummaryJson;
      this.lastPulled = parsed.pulled ?? 0;
      this.lastApplied = parsed.last_applied ?? 0;
      this.lastSequence = parsed.latest_sequence ?? parsed.last_applied ?? 0;
    } catch (_e) {
      // ignore
    }
    this.saveUiState();
    try {
      LibraryEvents.notify();
    } catch (_e) {
      // ignore
    }
  }

  statusHeadline(): string {
    if (!this.nativeAvailable) {
      return this.lastError || '原生模块未就绪';
    }
    if (this.syncInFlight) {
      return this.progressLabel || '正在同步…';
    }
    if (this.pairedServerId.length > 0) {
      const name = this.pairedServerName || this.pairedServerId;
      if (this.lastSyncAt > 0) {
        return `已与「${name}」配对 · ${this.formatRelative(this.lastSyncAt)}`;
      }
      return `已与「${name}」配对`;
    }
    return '尚未加入电脑，请先发现并配对';
  }

  resultDetail(): string {
    if (this.lastSyncAt <= 0) {
      return '还没有同步记录';
    }
    return `拉取 ${this.lastPulled} 条变更 · 序号 ${this.lastApplied || this.lastSequence}`;
  }

  formatRelative(atMs: number): string {
    const sec = Math.floor(Math.max(0, Date.now() - atMs) / 1000);
    if (sec < 45) {
      return '刚刚同步';
    }
    const min = Math.floor(sec / 60);
    if (min < 60) {
      return `${min} 分钟前同步`;
    }
    const hr = Math.floor(min / 60);
    if (hr < 24) {
      return `${hr} 小时前同步`;
    }
    return `${Math.floor(hr / 24)} 天前同步`;
  }

  /** 启动：若已配对且开启自动同步则后台跑一轮。 */
  async bootstrapAutoSync(): Promise<void> {
    if (this.autoSyncStarted) {
      return;
    }
    this.autoSyncStarted = true;
    if (!this.ensureClient()) {
      return;
    }
    if (!this.autoSyncEnabled || this.pairedServerId.length === 0) {
      Logger.info(TAG, 'bootstrapAutoSync skip');
      return;
    }
    Logger.info(TAG, 'bootstrapAutoSync begin');
    await this.connectAndSync();
  }

  async onForeground(): Promise<void> {
    // 冷启动时 onForeground 往往早于 bootstrap；交给 bootstrap 统一发起，避免双开。
    if (!this.autoSyncStarted) {
      return;
    }
    if (!this.ensureClient()) {
      return;
    }
    if (!this.autoSyncEnabled || this.pairedServerId.length === 0 || this.syncInFlight) {
      return;
    }
    // 距上次同步不足 2 分钟则跳过
    if (this.lastSyncAt > 0 && Date.now() - this.lastSyncAt < 120000) {
      return;
    }
    Logger.info(TAG, 'foreground auto sync');
    await this.connectAndSync();
  }

  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout(() => resolve(), ms);
    });
  }

  async discover(timeoutMs: number = 3000): Promise<ServerCandidateView[]> {
    this.setProgress('prepare', '正在发现局域网电脑…', 'discovering');
    this.lastError = '';
    Logger.info(TAG, `discover begin timeoutMs=${timeoutMs} native=${this.nativeAvailable}`);
    try {
      if (!this.ensureClient()) {
        this.candidates = [];
        this.setProgress('error', this.lastError || '无法初始化', 'error');
        return [];
      }

      const ctx = AppContext.get();
      const hits = await browseLanSyncServers(ctx, timeoutMs);
      Logger.info(TAG, `ohos mdns hits=${hits.length}`);
      let found: ServerCandidateView[] = [];
      for (let i = 0; i < hits.length; i++) {
        const hit = hits[i];
        Logger.info(TAG, `ohos mdns hit host=${hit.host}:${hit.port} name=${hit.serviceName}`);
        const json = lansync.addManual(hit.host, hit.port);
        if (!json) {
          Logger.warn(TAG, `addManual failed for ${hit.host}:${hit.port}: ${lansync.lastError()}`);
          continue;
        }
        const list = this.parseCandidates(`[${json}]`);
        if (list.length > 0) {
          found.push(list[0]);
        }
      }

      // 模拟器经 QEMU 网关 10.0.2.2 访问宿主机更稳（mDNS 常给出高延迟的局域网 IP）。
      if (this.isEmulatorDevice()) {
        const host = '10.0.2.2';
        const port = 18443;
        Logger.info(TAG, `emulator prefer addManual ${host}:${port}`);
        const json = lansync.addManual(host, port);
        if (json) {
          const list = this.parseCandidates(`[${json}]`);
          if (list.length > 0) {
            const c = list[0];
            found = [c, ...found.filter((x) => x.server_id !== c.server_id)];
          }
        } else {
          Logger.warn(TAG, `emulator prefer failed: ${lansync.lastError()}`);
        }
      }

      this.candidates = found;
      const err = lansync.lastError();
      if (err && found.length === 0) {
        this.lastError = err;
      }
      this.phase = this.pairedServerId.length > 0 ? 'ready' : 'idle';
      this.progressStep = 'idle';
      this.progressLabel = found.length > 0 ? `发现 ${found.length} 台电脑` : '未发现服务器';
      this.notify();
      return this.candidates;
    } catch (e) {
      this.lastError = `${e}`;
      this.setProgress('error', this.lastError, 'error');
      Logger.error(TAG, `discover failed: ${e}`);
      return [];
    }
  }

  async addManual(host: string, port: number): Promise<ServerCandidateView | null> {
    this.lastError = '';
    if (!this.ensureClient()) {
      this.notify();
      return null;
    }
    try {
      const json = lansync.addManual(host, port);
      if (!json) {
        this.lastError = lansync.lastError() || 'addManual failed';
        this.notify();
        return null;
      }
      const list = this.parseCandidates(`[${json}]`);
      const c = list[0] ?? null;
      if (c) {
        const rest = this.candidates.filter((x) => x.server_id !== c.server_id);
        this.candidates = [c, ...rest];
      }
      this.notify();
      return c;
    } catch (e) {
      this.lastError = `${e}`;
      this.notify();
      return null;
    }
  }

  async pair(serverId: string, passcode: string): Promise<boolean> {
    this.setProgress('prepare', '配对中…请在电脑上批准', 'pairing');
    this.lastError = '';
    Logger.info(TAG, `pair begin sid=${serverId}`);
    if (!this.ensureClient()) {
      this.setProgress('error', this.lastError || '无法初始化', 'error');
      return false;
    }
    try {
      const ok = await lansync.pair(serverId, passcode);
      if (!ok) {
        this.lastError = lansync.lastError() || 'pair failed';
        this.setProgress('error', this.lastError, 'error');
        Logger.warn(TAG, `pair failed: ${this.lastError}`);
        return false;
      }
      this.pairedServerId = serverId;
      this.restorePairing();
      this.setProgress('done', '配对成功', 'ready');
      this.saveUiState();
      Logger.info(TAG, `pair ok sid=${serverId}`);
      // 配对成功后自动同步（可离开页面继续）
      void this.connectAndSync();
      return true;
    } catch (e) {
      this.lastError = `${e}`;
      this.setProgress('error', this.lastError, 'error');
      Logger.error(TAG, `pair exception: ${e}`);
      return false;
    }
  }

  /** 电脑端已删除/撤销本机配对时的错误特征（勿把 transient session 错误当成拆对）。 */
  private isPairingInvalidError(err: string): boolean {
    const e = (err || '').toLowerCase();
    return e.indexOf('unknown device') >= 0
      || e.indexOf('device_revoked') >= 0
      || e.indexOf('device revoked') >= 0
      || e.indexOf('电脑已移除') >= 0
      || e.indexOf('连接被拒绝') >= 0
      || e.indexOf('设备已失效') >= 0;
  }

  private clearLocalPairingState(): void {
    this.pairedServerId = '';
    this.pairedServerName = '';
    this.phase = 'idle';
    this.progressStep = 'idle';
    this.progressLabel = '';
    this.saveUiState();
    this.notify();
  }

  private async handleSyncFailure(err: string): Promise<boolean> {
    this.lastError = err || '同步失败';
    if (this.isPairingInvalidError(this.lastError)) {
      Logger.warn(TAG, `pairing invalidated by server: ${this.lastError}`);
      try {
        lansync.unpair();
      } catch (_e) {
        // rust connect 可能已清过 pairing.json
      }
      this.clearLocalPairingState();
      const msg = this.lastError.indexOf('连接被拒绝') >= 0
        ? this.lastError
        : '连接被拒绝：电脑已移除此设备，请重新加入';
      this.setProgress('error', msg, 'error');
      return false;
    }
    this.setProgress('error', this.lastError, 'error');
    return false;
  }

  async connectAndSync(): Promise<boolean> {
    if (this.syncInFlight) {
      Logger.info(TAG, 'connectAndSync already in flight');
      return false;
    }
    this.syncInFlight = true;
    const gen = ++this.syncGeneration;
    this.lastError = '';
    this.setProgress('prepare', '准备连接…', 'connecting');
    if (!this.ensureClient()) {
      this.syncInFlight = false;
      this.setProgress('error', this.lastError || '无法初始化', 'error');
      return false;
    }
    if (this.pairedServerId.length === 0) {
      this.syncInFlight = false;
      this.lastError = '尚未配对';
      this.setProgress('error', this.lastError, 'error');
      return false;
    }
    try {
      try {
        const json = lansync.pairingStatus();
        const parsed = JSON.parse(json) as PairingStatusJson;
        const host = `${parsed.last_host ?? ''}`;
        const port = parsed.last_port ?? 18443;
        if (host.length > 0) {
          this.setProgress('prepare', `连接 ${host}:${port}…`, 'connecting');
          // 预检加短超时，避免坏地址拖死整次同步
          await Promise.race([
            this.addManual(host, port),
            this.delay(6000).then(() => {
              throw new Error('连接电脑超时');
            }),
          ]);
        } else if (this.candidates.length === 0) {
          this.setProgress('prepare', '重新发现服务器…', 'discovering');
          await this.discover(4000);
        }
      } catch (prepErr) {
        Logger.warn(TAG, `sync prep: ${prepErr}`);
        // 预检失败不立刻放弃：仍尝试 syncOnce（可能靠发现缓存）
      }

      if (gen !== this.syncGeneration) {
        return false;
      }

      this.setProgress('connecting', '正在建立会话…', 'connecting');
      // MemoryOutbox 进程内；每次同步前从 SQLite 再刷一次。
      const flushedIds = await SyncOutboxService.flushToNative();
      if (flushedIds.length > 0) {
        this.setProgress('syncing', `正在上传本地变更 ${flushedIds.length}…`, 'syncing');
      }
      let timedOut = false;
      const summary = await Promise.race([
        lansync.syncOnce(),
        this.delay(10000).then(() => {
          timedOut = true;
          return '{}';
        }),
      ]);
      if (gen !== this.syncGeneration) {
        return false;
      }
      // 超时后仍读一次 lastError：Rust 侧可能已返回「连接被拒绝」但 Promise.race 先到。
      const errAfter = lansync.lastError();
      if (timedOut) {
        Logger.warn(TAG, `syncOnce timed out after 10s lastError=${errAfter}`);
        if (errAfter && this.isPairingInvalidError(errAfter)) {
          return await this.handleSyncFailure(errAfter);
        }
        return await this.handleSyncFailure(
          errAfter || '连接超时。若电脑已删除此设备，请点「解除配对」后重新加入');
      }
      const err = errAfter;
      if (err && summary === '{}') {
        return await this.handleSyncFailure(err);
      }
      // syncOnce 成功后清已刷出的 outbox；被拒条目下次用户再改会重新入队。
      if (flushedIds.length > 0) {
        await SyncOutboxService.clearFlushed(flushedIds);
      }
      this.setProgress('syncing', '正在同步音乐库…', 'syncing');
      this.applySummary(summary || '{}');
      const detail = this.resultDetail();
      let fileNote = '';
      // 同步始终拉取全部待下载封面与音频；失败/未完成的下次自动同步或「立即同步」会继续。
      this.setProgress('syncing', '正在下载封面与音频…', 'syncing');
      const files = await SyncFileService.downloadPending(
        (done, total, title) => {
          if (gen !== this.syncGeneration) {
            return;
          }
          if (total <= 0) {
            return;
          }
          const label = title.length > 0 ? title : '文件';
          this.setProgress('syncing', `下载文件 ${done + 1}/${total}：${label}`, 'syncing');
        },
        20,
        () => gen === this.syncGeneration
      );
      if (gen !== this.syncGeneration) {
        return false;
      }
      const hadFileWork = files.ok + files.fail + files.coverOk + files.coverFail > 0 ||
        files.pendingLeft > 0 || files.coverPendingLeft > 0;
      if (hadFileWork) {
        fileNote = `；音频成功 ${files.ok}，失败 ${files.fail}`;
        if (files.pendingLeft > 0) {
          fileNote += `，待下载 ${files.pendingLeft}`;
        }
        if (files.coverOk + files.coverFail + files.coverPendingLeft > 0) {
          fileNote += `；封面成功 ${files.coverOk}，失败 ${files.coverFail}`;
          if (files.coverPendingLeft > 0) {
            fileNote += `，待下载 ${files.coverPendingLeft}`;
          }
        }
        if ((files.fail > 0 || files.coverFail > 0) && files.lastError.length > 0) {
          fileNote += `（${files.lastError}）`;
          this.lastError = files.lastError;
        }
      } else {
        fileNote = '；音频与封面已全部就绪';
      }
      this.setProgress('done', `${detail}${fileNote}`, 'ready');
      return true;
    } catch (e) {
      if (gen !== this.syncGeneration) {
        return false;
      }
      return await this.handleSyncFailure(`${e}`);
    } finally {
      if (gen === this.syncGeneration) {
        this.syncInFlight = false;
        this.notify();
      }
    }
  }

  async unpair(): Promise<void> {
    // 作废进行中的同步，避免超时后 UI 又被旧结果改回「已连接」
    this.syncGeneration += 1;
    this.syncInFlight = false;
    if (this.nativeAvailable && this.clientInited) {
      try {
        lansync.unpair();
      } catch (e) {
        Logger.error(TAG, `unpair: ${e}`);
      }
    }
    this.pairedServerId = '';
    this.pairedServerName = '';
    this.lastSyncSummary = '';
    this.lastSyncAt = 0;
    this.lastPulled = 0;
    this.lastApplied = 0;
    this.lastSequence = 0;
    this.phase = 'idle';
    this.progressStep = 'idle';
    this.progressLabel = '';
    this.saveUiState();
    this.notify();
  }
}
