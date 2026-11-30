import { Logger } from '../common/Logger';
import { LyricSearchCacheRepository } from '../db/LyricSearchCacheRepository';
import { LyricRepository } from '../db/LyricRepository';
import { MlLyricsInfo } from '../protocol/MlTypes';
import { Track } from '../model/Track';
import { LyricEvents } from './LyricEvents';
import { LyricSearchService } from './LyricSearchService';

const TAG = 'LyricAutoSearchService';
/** 与桌面 MATCH_VALUE_OK 一致：标题与歌手都匹配才会自动下载。 */
const MATCH_OK: number = 60;

/**
 * 切歌后若无歌词，自动搜索并下载最匹配结果；搜索结果缓存 30 天。
 */
export class LyricAutoSearchService {
  private static inflight: Set<string> = new Set<string>();

  static async tryForTrack(track: Track): Promise<boolean> {
    if (track.id.length === 0) {
      return false;
    }
    if (LyricAutoSearchService.inflight.has(track.id)) {
      return false;
    }
    const title: string = track.title.trim();
    const artist: string = track.artist.trim();
    if (title.length === 0 || artist.length === 0) {
      return false;
    }

    LyricAutoSearchService.inflight.add(track.id);
    try {
      const record = await LyricRepository.get(track.id);
      if (record !== null) {
        if (record.source === 'none') {
          return false;
        }
        if (record.content.trim().length > 0) {
          return false;
        }
      }

      let files: MlLyricsInfo[] = [];
      const cached = await LyricSearchCacheRepository.get(artist, title);
      if (cached !== null) {
        files = cached.files;
        Logger.info(TAG, `use cached search for ${artist} - ${title}, ${files.length} hits`);
      } else {
        const result = await LyricSearchService.search(artist, title, 0);
        files = result.files;
        await LyricSearchCacheRepository.save(artist, title, files);
        Logger.info(TAG, `searched ${artist} - ${title}, ${files.length} hits`);
      }

      const best: MlLyricsInfo | null = LyricAutoSearchService.pickBest(artist, title, files);
      if (best === null) {
        Logger.info(TAG, `no matched lyrics for ${artist} - ${title}`);
        return false;
      }

      const saved: boolean = await LyricSearchService.downloadAndSave(track.id, best);
      if (!saved) {
        return false;
      }
      LyricEvents.notify(track.id);
      Logger.info(TAG, `auto downloaded lyrics for ${artist} - ${title}, match=${best.matchValue}`);
      return true;
    } catch (error) {
      Logger.warn(TAG, `auto search failed: ${JSON.stringify(error)}`);
      return false;
    } finally {
      LyricAutoSearchService.inflight.delete(track.id);
    }
  }

  /**
   * 选出标题与歌手都匹配、且分值达到 MATCH_OK 的最佳结果。
   */
  private static pickBest(artist: string, title: string, files: MlLyricsInfo[]): MlLyricsInfo | null {
    const titleNorm: string = LyricAutoSearchService.normalize(title);
    const artistNorm: string = LyricAutoSearchService.normalize(artist);
    if (titleNorm.length === 0 || artistNorm.length === 0) {
      return null;
    }
    let best: MlLyricsInfo | null = null;
    for (let i = 0; i < files.length; i++) {
      const info: MlLyricsInfo = files[i];
      if (info.matchValue < MATCH_OK) {
        continue;
      }
      if (LyricAutoSearchService.normalize(info.title) !== titleNorm) {
        continue;
      }
      if (LyricAutoSearchService.normalize(info.artist) !== artistNorm) {
        continue;
      }
      if (best === null || info.matchValue > best.matchValue ||
        (info.matchValue === best.matchValue && info.downloads > best.downloads)) {
        best = info;
      }
    }
    return best;
  }

  private static normalize(text: string): string {
    return text.trim().toLowerCase().replace(/\s+/g, ' ');
  }
}
