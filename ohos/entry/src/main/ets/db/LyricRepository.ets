import { relationalStore } from '@kit.ArkData';
import { MusicDatabase } from './MusicDatabase';
import { LyricRecord } from '../model/Lyric';

function readText(rs: relationalStore.ResultSet, index: number): string {
  if (index < 0 || rs.isColumnNull(index)) {
    return '';
  }
  return rs.getString(index);
}

function readNumber(rs: relationalStore.ResultSet, index: number): number {
  if (index < 0 || rs.isColumnNull(index)) {
    return 0;
  }
  return rs.getLong(index);
}

export class LyricRepository {
  static async get(trackId: string): Promise<LyricRecord | null> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT track_id, content, offset_ms, source, updated_at FROM lyrics WHERE track_id = ? LIMIT 1',
      [trackId]);
    try {
      if (rs.goToNextRow()) {
        const record = new LyricRecord();
        record.trackId = readText(rs, rs.getColumnIndex('track_id'));
        record.content = readText(rs, rs.getColumnIndex('content'));
        record.offsetMs = readNumber(rs, rs.getColumnIndex('offset_ms'));
        record.source = readText(rs, rs.getColumnIndex('source'));
        record.updatedAt = readNumber(rs, rs.getColumnIndex('updated_at'));
        return record;
      }
    } finally {
      rs.close();
    }
    return null;
  }

  static async save(trackId: string, content: string, source: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const existing: LyricRecord | null = await LyricRepository.get(trackId);
    if (existing === null) {
      await store.executeSql(
        'INSERT INTO lyrics (track_id, content, offset_ms, source, updated_at) VALUES (?, ?, 0, ?, ?)',
        [trackId, content, source, Date.now()]);
    } else {
      await store.executeSql(
        'UPDATE lyrics SET content = ?, source = ?, updated_at = ? WHERE track_id = ?',
        [content, source, Date.now(), trackId]);
    }
  }

  static async setOffset(trackId: string, offsetMs: number): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const existing: LyricRecord | null = await LyricRepository.get(trackId);
    if (existing === null) {
      await store.executeSql(
        'INSERT INTO lyrics (track_id, content, offset_ms, source, updated_at) VALUES (?, ?, ?, ?, ?)',
        [trackId, '', offsetMs, 'local', Date.now()]);
    } else {
      await store.executeSql('UPDATE lyrics SET offset_ms = ?, updated_at = ? WHERE track_id = ?',
        [offsetMs, Date.now(), trackId]);
    }
  }

  static async remove(trackId: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('DELETE FROM lyrics WHERE track_id = ?', [trackId]);
  }

  /** 标记为无歌词，阻止自动搜索；保留已有偏移量。 */
  static async markNone(trackId: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const existing: LyricRecord | null = await LyricRepository.get(trackId);
    const offsetMs: number = existing === null ? 0 : existing.offsetMs;
    if (existing === null) {
      await store.executeSql(
        'INSERT INTO lyrics (track_id, content, offset_ms, source, updated_at) VALUES (?, ?, ?, ?, ?)',
        [trackId, '', offsetMs, 'none', Date.now()]);
    } else {
      await store.executeSql(
        'UPDATE lyrics SET content = ?, source = ?, updated_at = ? WHERE track_id = ?',
        ['', 'none', Date.now(), trackId]);
    }
  }

  static async isMarkedNone(trackId: string): Promise<boolean> {
    const record: LyricRecord | null = await LyricRepository.get(trackId);
    return record !== null && record.source === 'none';
  }
}
