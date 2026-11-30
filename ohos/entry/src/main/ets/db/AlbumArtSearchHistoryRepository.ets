import { relationalStore } from '@kit.ArkData';
import { AlbumArtQuery } from '../service/albumart/AlbumArtQuery';
import { MediaIdentity } from '../service/albumart/AlbumArtTypes';
import { MusicDatabase } from './MusicDatabase';

/** 与桌面一致：30 天内搜过的查询不再搜（失败也记）。 */
const CACHE_TTL_MS: number = 30 * 24 * 60 * 60 * 1000;

/**
 * 在线封面搜索历史。键为 lowercase(artist)|lowercase(album 或 title)。
 */
export class AlbumArtSearchHistoryRepository {
  static async wasSearchedRecently(candidates: MediaIdentity[]): Promise<boolean> {
    await AlbumArtSearchHistoryRepository.pruneExpired();
    for (let i = 0; i < candidates.length; i++) {
      const key: string = AlbumArtQuery.historyKey(candidates[i]);
      if (key.length === 0) {
        continue;
      }
      if (await AlbumArtSearchHistoryRepository.hasKey(key)) {
        return true;
      }
    }
    return false;
  }

  static async recordSearch(candidates: MediaIdentity[]): Promise<void> {
    const now: number = Date.now();
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    for (let i = 0; i < candidates.length; i++) {
      const key: string = AlbumArtQuery.historyKey(candidates[i]);
      if (key.length === 0) {
        continue;
      }
      await store.executeSql(
        'INSERT OR REPLACE INTO album_art_search_history (cache_key, searched_at) VALUES (?, ?)',
        [key, now]);
    }
    await AlbumArtSearchHistoryRepository.pruneExpired();
  }

  static async pruneExpired(): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const cutoff: number = Date.now() - CACHE_TTL_MS;
    await store.executeSql(
      'DELETE FROM album_art_search_history WHERE searched_at > 0 AND searched_at < ?',
      [cutoff]);
  }

  private static async hasKey(key: string): Promise<boolean> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT searched_at FROM album_art_search_history WHERE cache_key = ? LIMIT 1',
      [key]);
    try {
      if (!rs.goToNextRow()) {
        return false;
      }
      const searchedAt: number = rs.isColumnNull(rs.getColumnIndex('searched_at')) ?
        0 : rs.getLong(rs.getColumnIndex('searched_at'));
      if (searchedAt > 0 && Date.now() - searchedAt > CACHE_TTL_MS) {
        await store.executeSql('DELETE FROM album_art_search_history WHERE cache_key = ?', [key]);
        return false;
      }
      return true;
    } finally {
      rs.close();
    }
  }
}
