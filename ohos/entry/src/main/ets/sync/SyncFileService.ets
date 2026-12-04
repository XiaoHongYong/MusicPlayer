import { Logger } from '../common/Logger';
import { AppContext } from '../common/AppContext';
import { Track } from '../model/Track';
import { TrackRepository } from '../db/TrackRepository';
import { CoverService } from '../service/CoverService';
import { LibraryEvents } from '../service/LibraryEvents';
import { fileIo as fs, hash } from '@kit.CoreFileKit';
import lansync from 'liblansync.so';

const TAG = 'SyncFileService';
const DEFAULT_BATCH = 20;

interface DownloadSummary {
  file_id?: string;
  path?: string;
  size?: number;
  sha256?: string;
  /** prepare 后发现本地已有相同 sha256，跳过了分块传输。 */
  reused?: boolean;
}

export class FileDownloadResult {
  ok: number = 0;
  fail: number = 0;
  coverOk: number = 0;
  coverFail: number = 0;
  /** 本轮结束后仍待下载的音频数量（含本次失败）。 */
  pendingLeft: number = 0;
  /** 本轮结束后仍待下载的封面数量。 */
  coverPendingLeft: number = 0;
  lastError: string = '';
}

class BatchDownloadResult {
  ok: number = 0;
  fail: number = 0;
  lastError: string = '';
}

type DownloadKind = 'cover' | 'audio';

/**
 * 元数据同步完成后，按 sync_cover_file_id / sync_file_id 拉取缺失的封面与音频。
 * 会分批循环直到没有待下载项，或连续整批失败。
 */
export class SyncFileService {
  private static inFlight: boolean = false;

  private static coverDir(): string {
    const dir = `${AppContext.get().filesDir}/covers`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (_e) {
      // ignore
    }
    return dir;
  }

  /** 音频落盘后若无封面，尝试从文件内嵌图抽取。 */
  private static async tryExtractCover(trackId: string, audioPath: string): Promise<void> {
    try {
      const dest = `${SyncFileService.coverDir()}/${trackId}.jpg`;
      const saved = await CoverService.extractFromAudio(audioPath, dest);
      if (saved.length > 0) {
        await TrackRepository.setCoverPath(trackId, saved);
        Logger.info(TAG, `cover extracted track=${trackId}`);
      }
    } catch (e) {
      Logger.warn(TAG, `cover extract skip track=${trackId}: ${e}`);
    }
  }

  private static parseDownloadSummary(summaryJson: string): DownloadSummary {
    const err = lansync.lastError();
    if ((!summaryJson || summaryJson === '{}') && err && err.length > 0) {
      throw new Error(err);
    }
    if (!summaryJson || summaryJson.length === 0) {
      throw new Error(err || 'empty download response');
    }
    return JSON.parse(summaryJson) as DownloadSummary;
  }

  /** 与服务端 sha256 比对（大小写不敏感）；失败则删掉坏文件。 */
  private static async verifySha256(path: string, expected: string): Promise<void> {
    const want = expected.trim().toLowerCase();
    if (want.length === 0) {
      return;
    }
    const got = (await hash.hash(path, 'sha256')).trim().toLowerCase();
    if (got !== want) {
      try {
        fs.unlinkSync(path);
      } catch (_e) {
        // ignore
      }
      throw new Error(`sha256 mismatch want=${want} got=${got}`);
    }
  }

  private static async downloadBatch(
    pending: Track[],
    kind: DownloadKind,
    overallDone: number,
    pendingTotal: number,
    onProgress?: (done: number, total: number, title: string) => void,
    shouldContinue?: () => boolean
  ): Promise<BatchDownloadResult> {
    const batch = new BatchDownloadResult();
    let done = overallDone;

    for (let i = 0; i < pending.length; i++) {
      if (shouldContinue && !shouldContinue()) {
        break;
      }
      const track = pending[i];
      const fileId = kind === 'cover' ? track.syncCoverFileId : track.syncFileId;
      if (fileId.length === 0) {
        continue;
      }
      if (onProgress) {
        onProgress(done, pendingTotal, track.title.length > 0 ? track.title : fileId);
      }
      try {
        const summaryJson = await lansync.downloadFile(fileId);
        const summary = SyncFileService.parseDownloadSummary(summaryJson);
        const path = `${summary.path ?? ''}`;
        if (path.length === 0) {
          throw new Error(`empty path json=${summaryJson}`);
        }
        const sha = `${summary.sha256 ?? ''}`.trim().toLowerCase();
        const reused = summary.reused === true;
        // 复用路径已在原生侧校验存在；新下载仍做 sha256 校验。
        if (!reused) {
          await SyncFileService.verifySha256(path, sha);
        }
        if (kind === 'cover') {
          await TrackRepository.setCoverPath(track.id, path);
        } else {
          await TrackRepository.setFilePath(track.id, path, summary.size ?? track.fileSize);
          const refreshed = await TrackRepository.getById(track.id);
          if (refreshed === null || refreshed.coverPath.length === 0) {
            await SyncFileService.tryExtractCover(track.id, path);
          }
        }
        batch.ok += 1;
        done += 1;
        Logger.info(TAG,
          `${kind} ${reused ? 'reuse' : 'download'} ok id=${fileId} path=${path}`);
      } catch (e) {
        const msg = `${e}`;
        Logger.warn(TAG, `${kind} download fail id=${fileId} title=${track.title}: ${msg}`);
        batch.lastError = msg;
        batch.fail += 1;
      }
    }
    return batch;
  }

  private static async drainPending(
    kind: DownloadKind,
    batchSize: number,
    result: FileDownloadResult,
    onProgress?: (done: number, total: number, title: string) => void,
    shouldContinue?: () => boolean
  ): Promise<void> {
    let consecutiveFullFailBatches = 0;
    let overallDone = 0;

    while (true) {
      if (shouldContinue && !shouldContinue()) {
        Logger.info(TAG, `downloadPending ${kind} cancelled by caller`);
        break;
      }
      const pendingTotal = kind === 'cover' ?
        await TrackRepository.countPendingCoverDownloads() :
        await TrackRepository.countPendingFileDownloads();
      if (pendingTotal === 0) {
        break;
      }
      const pending = kind === 'cover' ?
        await TrackRepository.listPendingCoverDownloads(batchSize) :
        await TrackRepository.listPendingFileDownloads(batchSize);
      if (pending.length === 0) {
        break;
      }
      Logger.info(TAG, `downloadPending ${kind} batch=${pending.length} left≈${pendingTotal}`);
      const batch = await SyncFileService.downloadBatch(
        pending, kind, overallDone, pendingTotal, onProgress, shouldContinue);
      overallDone += batch.ok;
      if (kind === 'cover') {
        result.coverOk += batch.ok;
        result.coverFail += batch.fail;
      } else {
        result.ok += batch.ok;
        result.fail += batch.fail;
      }
      if (batch.lastError.length > 0) {
        result.lastError = batch.lastError;
      }
      if (batch.ok > 0) {
        LibraryEvents.notify();
        consecutiveFullFailBatches = 0;
      } else if (batch.fail > 0) {
        consecutiveFullFailBatches += 1;
        if (consecutiveFullFailBatches >= 2) {
          Logger.error(TAG,
            `downloadPending ${kind} abort after ${consecutiveFullFailBatches} failed batches ` +
              `lastError=${result.lastError}`);
          break;
        }
      } else {
        break;
      }
    }
  }

  static async downloadPending(
    onProgress?: (done: number, total: number, title: string) => void,
    batchSize: number = DEFAULT_BATCH,
    shouldContinue?: () => boolean
  ): Promise<FileDownloadResult> {
    const result = new FileDownloadResult();
    if (SyncFileService.inFlight) {
      Logger.warn(TAG, 'downloadPending skipped: already in flight');
      result.pendingLeft = await TrackRepository.countPendingFileDownloads();
      result.coverPendingLeft = await TrackRepository.countPendingCoverDownloads();
      return result;
    }
    SyncFileService.inFlight = true;
    try {
      const batch = batchSize > 0 ? batchSize : DEFAULT_BATCH;
      // 先拉目录封面，再拉音频；无目录封面时音频落盘后仍尝试内嵌抽取。
      await SyncFileService.drainPending('cover', batch, result, onProgress, shouldContinue);
      await SyncFileService.drainPending('audio', batch, result, onProgress, shouldContinue);

      result.pendingLeft = await TrackRepository.countPendingFileDownloads();
      result.coverPendingLeft = await TrackRepository.countPendingCoverDownloads();
      if (onProgress) {
        const shown = result.ok + result.fail + result.coverOk + result.coverFail;
        onProgress(shown,
          Math.max(shown, result.ok + result.pendingLeft + result.coverOk + result.coverPendingLeft),
          '');
      }
      Logger.info(TAG,
        `downloadPending done audioOk=${result.ok} audioFail=${result.fail} ` +
          `coverOk=${result.coverOk} coverFail=${result.coverFail} ` +
          `pendingLeft=${result.pendingLeft} coverPendingLeft=${result.coverPendingLeft}`);
      return result;
    } finally {
      SyncFileService.inFlight = false;
    }
  }
}
