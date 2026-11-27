import { relationalStore } from '@kit.ArkData';
import { MusicDatabase } from './MusicDatabase';

/**
 * 简单的键值状态表，用于保存播放队列、位置等恢复信息。
 */
export class AppStateRepository {
  static async get(key: string): Promise<string> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT value FROM app_state WHERE key = ? LIMIT 1', [key]);
    let value: string = '';
    try {
      if (rs.goToNextRow()) {
        value = rs.isColumnNull(rs.getColumnIndex('value')) ? '' : rs.getString(rs.getColumnIndex('value'));
      }
    } finally {
      rs.close();
    }
    return value;
  }

  static async set(key: string, value: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql(
      'INSERT OR REPLACE INTO app_state (key, value) VALUES (?, ?)', [key, value]);
  }

  static async remove(key: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('DELETE FROM app_state WHERE key = ?', [key]);
  }
}
