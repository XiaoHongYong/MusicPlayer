import { Logger } from '../common/Logger';
import { TrackRepository } from '../db/TrackRepository';
import { LibraryEvents } from '../service/LibraryEvents';
import lansync from 'liblansync.so';

const TAG = 'SyncFileService';

interface DownloadSummary {
  file_id?: string;
  path?: string;
  size?: number;
  sha256?: string;
}

export class FileDownloadResult {
  ok: number = 0;
  fail: number = 0;
}

/**
 * 元数据同步完成后，按 sync_file_id 拉取缺失的音频文件。
 */
export class SyncFileService {
  private static inFlight: boolean = false;

  static async downloadPending(
    onProgress?: (done: number, total: number, title: string) => void,
    limit: number = 30
  ): Promise<FileDownloadResult> {
    const result = new FileDownloadResult();
    if (SyncFileService.inFlight) {
      return result;
    }
    SyncFileService.inFlight = true;
    try {
      const pending = await TrackRepository.listPendingFileDownloads(limit);
      const total = pending.length;
      if (total === 0) {
        return result;
      }
      Logger.info(TAG, `downloadPending count=${total}`);
      for (let i = 0; i < pending.length; i++) {
        const track = pending[i];
        const fileId = track.syncFileId;
        if (fileId.length === 0) {
          continue;
        }
        if (onProgress) {
          onProgress(i, total, track.title.length > 0 ? track.title : fileId);
        }
        try {
          const summaryJson = await lansync.downloadFile(fileId);
          const err = lansync.lastError();
          if (err && err.length > 0 && (!summaryJson || summaryJson === '{}')) {
            Logger.warn(TAG, `download fail id=${fileId} err=${err}`);
            result.fail += 1;
            continue;
          }
          const parsed = JSON.parse(summaryJson) as DownloadSummary;
          const path = `${parsed.path ?? ''}`;
          if (path.length === 0) {
            Logger.warn(TAG, `download empty path id=${fileId} json=${summaryJson}`);
            result.fail += 1;
            continue;
          }
          await TrackRepository.setFilePath(track.id, path, parsed.size ?? track.fileSize);
          result.ok += 1;
        } catch (e) {
          Logger.error(TAG, `download exception id=${fileId}: ${e}`);
          result.fail += 1;
        }
      }
      if (result.ok > 0) {
        LibraryEvents.notify();
      }
      if (onProgress) {
        onProgress(total, total, '');
      }
      Logger.info(TAG, `downloadPending done ok=${result.ok} fail=${result.fail}`);
      return result;
    } finally {
      SyncFileService.inFlight = false;
    }
  }
}
