import { relationalStore } from '@kit.ArkData';
import { MusicDatabase } from './MusicDatabase';
import { MlLyricsInfo } from '../protocol/MlTypes';

/** 搜索结果最长保留 30 天。 */
const CACHE_TTL_MS: number = 30 * 24 * 60 * 60 * 1000;

/** JSON 反序列化用的扁平结构。 */
class CachedLyricInfoJson {
  artist: string = '';
  title: string = '';
  album: string = '';
  uploader: string = '';
  link: string = '';
  timeLength: number = 0;
  rate: number = 0;
  rateCount: number = 0;
  downloads: number = 0;
  matchValue: number = 0;
}

/** 兼容旧版纯数组，以及带分页信息的包装对象。 */
class CachedSearchPayload {
  files: CachedLyricInfoJson[] = [];
  pageCount: number = 1;
  curPage: number = 0;
}

export class LyricSearchCacheEntry {
  cacheKey: string = '';
  artist: string = '';
  title: string = '';
  files: MlLyricsInfo[] = [];
  pageCount: number = 1;
  curPage: number = 0;
  searchedAt: number = 0;
}

/**
 * 在线歌词搜索结果缓存。按 artist|title 键存，超过 30 天自动清理。
 */
export class LyricSearchCacheRepository {
  static cacheKey(artist: string, title: string): string {
    return `${artist.trim().toLowerCase()}\n${title.trim().toLowerCase()}`;
  }

  static async get(artist: string, title: string): Promise<LyricSearchCacheEntry | null> {
    await LyricSearchCacheRepository.pruneExpired();
    const key: string = LyricSearchCacheRepository.cacheKey(artist, title);
    if (key.trim().length <= 1) {
      return null;
    }
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT cache_key, artist, title, result_json, searched_at FROM lyric_search_cache WHERE cache_key = ? LIMIT 1',
      [key]);
    try {
      if (!rs.goToNextRow()) {
        return null;
      }
      const searchedAt: number = rs.isColumnNull(rs.getColumnIndex('searched_at')) ?
        0 : rs.getLong(rs.getColumnIndex('searched_at'));
      if (searchedAt > 0 && Date.now() - searchedAt > CACHE_TTL_MS) {
        await store.executeSql('DELETE FROM lyric_search_cache WHERE cache_key = ?', [key]);
        return null;
      }
      const entry = new LyricSearchCacheEntry();
      entry.cacheKey = rs.getString(rs.getColumnIndex('cache_key'));
      entry.artist = rs.isColumnNull(rs.getColumnIndex('artist')) ?
        '' : rs.getString(rs.getColumnIndex('artist'));
      entry.title = rs.isColumnNull(rs.getColumnIndex('title')) ?
        '' : rs.getString(rs.getColumnIndex('title'));
      entry.searchedAt = searchedAt;
      const json: string = rs.isColumnNull(rs.getColumnIndex('result_json')) ?
        '[]' : rs.getString(rs.getColumnIndex('result_json'));
      const payload: CachedSearchPayload = LyricSearchCacheRepository.parsePayload(json);
      entry.files = LyricSearchCacheRepository.toMlFiles(payload.files);
      entry.pageCount = payload.pageCount > 0 ? payload.pageCount : 1;
      entry.curPage = payload.curPage >= 0 ? payload.curPage : 0;
      return entry;
    } finally {
      rs.close();
    }
  }

  static async save(artist: string, title: string, files: MlLyricsInfo[],
    pageCount: number = 1, curPage: number = 0): Promise<void> {
    const key: string = LyricSearchCacheRepository.cacheKey(artist, title);
    if (key.trim().length <= 1) {
      return;
    }
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rows: CachedLyricInfoJson[] = [];
    for (let i = 0; i < files.length; i++) {
      const item: MlLyricsInfo = files[i];
      const row = new CachedLyricInfoJson();
      row.artist = item.artist;
      row.title = item.title;
      row.album = item.album;
      row.uploader = item.uploader;
      row.link = item.link;
      row.timeLength = item.timeLength;
      row.rate = item.rate;
      row.rateCount = item.rateCount;
      row.downloads = item.downloads;
      row.matchValue = item.matchValue;
      rows.push(row);
    }
    const payload = new CachedSearchPayload();
    payload.files = rows;
    payload.pageCount = pageCount > 0 ? pageCount : 1;
    payload.curPage = curPage >= 0 ? curPage : 0;
    const now: number = Date.now();
    await store.executeSql(
      'INSERT OR REPLACE INTO lyric_search_cache (cache_key, artist, title, result_json, searched_at) VALUES (?, ?, ?, ?, ?)',
      [key, artist.trim(), title.trim(), JSON.stringify(payload), now]);
    await LyricSearchCacheRepository.pruneExpired();
  }

  static async pruneExpired(): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const cutoff: number = Date.now() - CACHE_TTL_MS;
    await store.executeSql('DELETE FROM lyric_search_cache WHERE searched_at > 0 AND searched_at < ?',
      [cutoff]);
  }

  private static parsePayload(json: string): CachedSearchPayload {
    const empty = new CachedSearchPayload();
    try {
      const parsed: Object = JSON.parse(json) as Object;
      // 旧版：直接存数组。
      if (Array.isArray(parsed)) {
        empty.files = parsed as CachedLyricInfoJson[];
        return empty;
      }
      const obj = parsed as CachedSearchPayload;
      if (Array.isArray(obj.files)) {
        empty.files = obj.files;
      }
      if (typeof obj.pageCount === 'number' && obj.pageCount > 0) {
        empty.pageCount = obj.pageCount;
      }
      if (typeof obj.curPage === 'number' && obj.curPage >= 0) {
        empty.curPage = obj.curPage;
      }
      return empty;
    } catch (_error) {
      return empty;
    }
  }

  private static toMlFiles(rows: CachedLyricInfoJson[]): MlLyricsInfo[] {
    const list: MlLyricsInfo[] = [];
    for (let i = 0; i < rows.length; i++) {
      const row: CachedLyricInfoJson = rows[i];
      const info = new MlLyricsInfo();
      info.artist = row.artist ?? '';
      info.title = row.title ?? '';
      info.album = row.album ?? '';
      info.uploader = row.uploader ?? '';
      info.link = row.link ?? '';
      info.timeLength = row.timeLength ?? 0;
      info.rate = row.rate ?? 0;
      info.rateCount = row.rateCount ?? 0;
      info.downloads = row.downloads ?? 0;
      info.matchValue = row.matchValue ?? 0;
      list.push(info);
    }
    return list;
  }
}
