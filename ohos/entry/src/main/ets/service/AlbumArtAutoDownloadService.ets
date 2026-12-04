import { fileIo as fs } from '@kit.CoreFileKit';
import { AppSettings } from '../common/AppSettings';
import { Logger } from '../common/Logger';
import { AlbumArtSearchHistoryRepository } from '../db/AlbumArtSearchHistoryRepository';
import { TrackRepository } from '../db/TrackRepository';
import { Track } from '../model/Track';
import { AlbumArtQuery } from './albumart/AlbumArtQuery';
import { ChinaAlbumArtSource } from './albumart/ChinaAlbumArtSource';
import { MusicBrainzAlbumArtSource } from './albumart/MusicBrainzAlbumArtSource';
import { AlbumArtSourceMode } from '../common/AppSettings';
import {
  AlbumArtImageData,
  AlbumArtSearchResult,
  IAlbumArtSource,
  MediaIdentity
} from './albumart/AlbumArtTypes';
import { CoverEvents } from './CoverEvents';
import { CoverService } from './CoverService';
import { ImportService } from './ImportService';
import { LibraryEvents } from './LibraryEvents';
import { SyncOutboxService } from '../sync/SyncOutboxService';

const TAG = 'AlbumArtAutoDownload';
const TASK_INTERVAL_MS: number = 5000;

class AlbumArtTask {
  trackId: string = '';
  candidates: MediaIdentity[] = [];
}

/**
 * 切歌后若无封面，后台搜索并下载；协议与桌面一致（MusicBrainz → 国内源）。
 * 落盘到 covers/{trackId}.jpg 并写 cover_path；在线下载成功后入 sync outbox 回传桌面。
 */
export class AlbumArtAutoDownloadService {
  private static queue: AlbumArtTask[] = [];
  private static queuedIds: Set<string> = new Set<string>();
  private static inflight: Set<string> = new Set<string>();
  private static running: boolean = false;

  static tryForTrack(track: Track): void {
    void AlbumArtAutoDownloadService.enqueue(track);
  }

  private static async enqueue(track: Track): Promise<void> {
    if (track.id.length === 0) {
      return;
    }
    if (!(await AppSettings.albumArtAutoDownload())) {
      return;
    }
    if (AlbumArtAutoDownloadService.inflight.has(track.id) ||
      AlbumArtAutoDownloadService.queuedIds.has(track.id)) {
      return;
    }

    try {
      const fresh: Track | null = await TrackRepository.getById(track.id);
      const current: Track = fresh !== null ? fresh : track;
      if (AlbumArtAutoDownloadService.hasUsableCover(current.coverPath)) {
        return;
      }

      // 本地音频有内嵌图时先抽，避免无谓上网。
      if (current.filePath.length > 0 && fs.accessSync(current.filePath)) {
        const dest: string = `${ImportService.coverDir()}/${current.id}.jpg`;
        const extracted: string = await CoverService.extractFromAudio(current.filePath, dest);
        if (extracted.length > 0) {
          await TrackRepository.setCoverPath(current.id, extracted);
          CoverEvents.notify(current.id);
          LibraryEvents.notify();
          Logger.info(TAG, `extracted embedded cover for ${current.id}`);
          return;
        }
      }

      const candidates: MediaIdentity[] = AlbumArtQuery.extractCandidates(
        current.artist, current.album, current.title, current.filePath);
      if (candidates.length === 0) {
        Logger.info(TAG, `no identity candidates for ${current.id}`);
        return;
      }
      if (await AlbumArtSearchHistoryRepository.wasSearchedRecently(candidates)) {
        Logger.info(TAG, `skip recently searched ${AlbumArtQuery.historyKey(candidates[0])}`);
        return;
      }

      // 入队即记历史：失败也不在一个月内重试。
      await AlbumArtSearchHistoryRepository.recordSearch(candidates);

      const task = new AlbumArtTask();
      task.trackId = current.id;
      task.candidates = candidates;
      AlbumArtAutoDownloadService.queuedIds.add(current.id);
      AlbumArtAutoDownloadService.queue.push(task);
      void AlbumArtAutoDownloadService.pump();
    } catch (error) {
      Logger.warn(TAG, `enqueue failed: ${JSON.stringify(error)}`);
    }
  }

  private static async pump(): Promise<void> {
    if (AlbumArtAutoDownloadService.running) {
      return;
    }
    AlbumArtAutoDownloadService.running = true;
    try {
      while (AlbumArtAutoDownloadService.queue.length > 0) {
        const task: AlbumArtTask | undefined = AlbumArtAutoDownloadService.queue.shift();
        if (task === undefined) {
          break;
        }
        AlbumArtAutoDownloadService.queuedIds.delete(task.trackId);
        AlbumArtAutoDownloadService.inflight.add(task.trackId);
        try {
          await AlbumArtAutoDownloadService.processTask(task);
        } catch (error) {
          Logger.warn(TAG, `process failed ${task.trackId}: ${JSON.stringify(error)}`);
        } finally {
          AlbumArtAutoDownloadService.inflight.delete(task.trackId);
        }
        if (AlbumArtAutoDownloadService.queue.length > 0) {
          await AlbumArtAutoDownloadService.sleep(TASK_INTERVAL_MS);
        }
      }
    } finally {
      AlbumArtAutoDownloadService.running = false;
    }
  }

  private static async processTask(task: AlbumArtTask): Promise<void> {
    const fresh: Track | null = await TrackRepository.getById(task.trackId);
    if (fresh === null) {
      return;
    }
    if (AlbumArtAutoDownloadService.hasUsableCover(fresh.coverPath)) {
      return;
    }

    const mode: AlbumArtSourceMode = await AppSettings.albumArtSource();
    const sources: IAlbumArtSource[] = AlbumArtAutoDownloadService.createSources(mode);
    for (let s = 0; s < sources.length; s++) {
      const source: IAlbumArtSource = sources[s];
      for (let c = 0; c < task.candidates.length; c++) {
        const query: MediaIdentity = task.candidates[c];
        let results: AlbumArtSearchResult[] = [];
        try {
          results = await source.search(query);
        } catch (error) {
          Logger.warn(TAG, `${source.name()} search error: ${error}`);
          continue;
        }
        if (results.length === 0) {
          if (source.lastError().length > 0) {
            Logger.info(TAG, `${source.name()} no result: ${source.lastError()}`);
          }
          continue;
        }
        for (let r = 0; r < results.length; r++) {
          const image: AlbumArtImageData | null = await source.downloadImage(results[r]);
          if (image === null) {
            continue;
          }
          const saved: string = AlbumArtAutoDownloadService.saveImage(task.trackId, image);
          if (saved.length === 0) {
            continue;
          }
          await TrackRepository.setCoverPath(task.trackId, saved);
          await SyncOutboxService.enqueueCoverUpsert(task.trackId, image.bytes, image.ext);
          CoverEvents.notify(task.trackId);
          LibraryEvents.notify();
          Logger.info(TAG,
            `downloaded ${results[r].sourceName} cover for ${task.trackId} score=${results[r].score}`);
          return;
        }
      }
    }
    Logger.info(TAG, `all sources failed for ${task.trackId}`);
  }

  private static createSources(mode: AlbumArtSourceMode): IAlbumArtSource[] {
    if (mode === 'musicbrainz') {
      return [new MusicBrainzAlbumArtSource()];
    }
    if (mode === 'china') {
      return [new ChinaAlbumArtSource()];
    }
    return [new MusicBrainzAlbumArtSource(), new ChinaAlbumArtSource()];
  }

  private static saveImage(trackId: string, image: AlbumArtImageData): string {
    try {
      // UI / 清理逻辑只认 covers/{id}.jpg；非 jpg 也按 jpg 落盘（字节原样保留）。
      const path: string = `${ImportService.coverDir()}/${trackId}.jpg`;
      const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        const copy: ArrayBuffer = new ArrayBuffer(image.bytes.length);
        new Uint8Array(copy).set(image.bytes);
        fs.writeSync(file.fd, copy);
      } finally {
        fs.closeSync(file);
      }
      return path;
    } catch (error) {
      Logger.warn(TAG, `save image failed: ${JSON.stringify(error)}`);
      return '';
    }
  }

  private static hasUsableCover(coverPath: string): boolean {
    if (coverPath.length === 0) {
      return false;
    }
    try {
      return fs.accessSync(coverPath);
    } catch (_error) {
      return false;
    }
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), ms);
    });
  }
}
