import { Logger } from '../common/Logger';
import { TrackRepository } from '../db/TrackRepository';
import { LibraryEvents } from '../service/LibraryEvents';
import lansync from 'liblansync.so';

const TAG = 'SyncFileService';
const DEFAULT_BATCH = 20;

interface DownloadSummary {
  file_id?: string;
  path?: string;
  size?: number;
  sha256?: string;
}

export class FileDownloadResult {
  ok: number = 0;
  fail: number = 0;
  /** 本轮结束后仍待下载的数量（含本次失败）。 */
  pendingLeft: number = 0;
  lastError: string = '';
}

/**
 * 元数据同步完成后，按 sync_file_id 拉取缺失的音频文件。
 * 会分批循环直到没有待下载项，或连续整批失败。
 */
export class SyncFileService {
  private static inFlight: boolean = false;

  static async downloadPending(
    onProgress?: (done: number, total: number, title: string) => void,
    batchSize: number = DEFAULT_BATCH,
    shouldContinue?: () => boolean
  ): Promise<FileDownloadResult> {
    const result = new FileDownloadResult();
    if (SyncFileService.inFlight) {
      Logger.warn(TAG, 'downloadPending skipped: already in flight');
      result.pendingLeft = await TrackRepository.countPendingFileDownloads();
      return result;
    }
    SyncFileService.inFlight = true;
    try {
      const batch = batchSize > 0 ? batchSize : DEFAULT_BATCH;
      let overallDone = 0;
      let consecutiveFullFailBatches = 0;

      while (true) {
        if (shouldContinue && !shouldContinue()) {
          Logger.info(TAG, 'downloadPending cancelled by caller');
          break;
        }
        const pendingTotal = await TrackRepository.countPendingFileDownloads();
        if (pendingTotal === 0) {
          result.pendingLeft = 0;
          break;
        }
        const pending = await TrackRepository.listPendingFileDownloads(batch);
        if (pending.length === 0) {
          result.pendingLeft = pendingTotal;
          break;
        }
        Logger.info(TAG, `downloadPending batch=${pending.length} left≈${pendingTotal}`);
        let batchOk = 0;
        let batchFail = 0;

        for (let i = 0; i < pending.length; i++) {
          if (shouldContinue && !shouldContinue()) {
            break;
          }
          const track = pending[i];
          const fileId = track.syncFileId;
          if (fileId.length === 0) {
            continue;
          }
          if (onProgress) {
            onProgress(overallDone, pendingTotal, track.title.length > 0 ? track.title : fileId);
          }
          try {
            const summaryJson = await lansync.downloadFile(fileId);
            const err = lansync.lastError();
            if ((!summaryJson || summaryJson === '{}') && err && err.length > 0) {
              Logger.warn(TAG, `download fail id=${fileId} title=${track.title} err=${err}`);
              result.lastError = err;
              result.fail += 1;
              batchFail += 1;
              continue;
            }
            if (!summaryJson || summaryJson.length === 0) {
              Logger.warn(TAG, `download empty json id=${fileId}`);
              result.lastError = err || 'empty download response';
              result.fail += 1;
              batchFail += 1;
              continue;
            }
            const parsed = JSON.parse(summaryJson) as DownloadSummary;
            const path = `${parsed.path ?? ''}`;
            if (path.length === 0) {
              const msg = err && err.length > 0 ? err : `empty path json=${summaryJson}`;
              Logger.warn(TAG, `download empty path id=${fileId} err=${msg}`);
              result.lastError = msg;
              result.fail += 1;
              batchFail += 1;
              continue;
            }
            await TrackRepository.setFilePath(track.id, path, parsed.size ?? track.fileSize);
            result.ok += 1;
            batchOk += 1;
            overallDone += 1;
            Logger.info(TAG, `download ok id=${fileId} path=${path}`);
          } catch (e) {
            const msg = `${e}`;
            Logger.error(TAG, `download exception id=${fileId}: ${msg}`);
            result.lastError = msg;
            result.fail += 1;
            batchFail += 1;
          }
        }

        if (batchOk > 0) {
          LibraryEvents.notify();
          consecutiveFullFailBatches = 0;
        } else if (batchFail > 0) {
          consecutiveFullFailBatches += 1;
          // 整批全失败：避免死循环打爆电脑/日志
          if (consecutiveFullFailBatches >= 2) {
            Logger.error(TAG,
              `downloadPending abort after ${consecutiveFullFailBatches} failed batches lastError=${result.lastError}`);
            break;
          }
        } else {
          break;
        }
      }

      result.pendingLeft = await TrackRepository.countPendingFileDownloads();
      if (onProgress) {
        const shown = result.ok + result.fail;
        onProgress(shown, Math.max(shown, result.ok + result.pendingLeft), '');
      }
      Logger.info(TAG,
        `downloadPending done ok=${result.ok} fail=${result.fail} pendingLeft=${result.pendingLeft}`);
      return result;
    } finally {
      SyncFileService.inFlight = false;
    }
  }
}
