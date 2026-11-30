import { relationalStore } from '@kit.ArkData';
import { Format } from '../common/Format';
import { MusicDatabase } from './MusicDatabase';
import { LyricRecord, LyricSearchHit } from '../model/Lyric';
import { SyncOutboxService } from '../sync/SyncOutboxService';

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

  static async save(trackId: string, content: string, source: string,
    fromSync: boolean = false): Promise<void> {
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
    if (!fromSync) {
      await SyncOutboxService.enqueueLyricsUpsert(trackId, content, source);
    }
  }

  static async setOffset(trackId: string, offsetMs: number, fromSync: boolean = false): Promise<void> {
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
    if (!fromSync && existing !== null && existing.content.trim().length > 0) {
      await SyncOutboxService.enqueueLyricsUpsert(trackId, existing.content, existing.source, offsetMs);
    }
  }

  static async remove(trackId: string, fromSync: boolean = false): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('DELETE FROM lyrics WHERE track_id = ?', [trackId]);
    if (!fromSync) {
      await SyncOutboxService.enqueueLyricsDelete(trackId);
    }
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

  /** 按歌词正文模糊搜索，返回去标签后的片段。 */
  static async searchContent(query: string, limit: number = 30): Promise<LyricSearchHit[]> {
    const q: string = query.trim();
    if (q.length === 0) {
      return [];
    }
    const capped: number = Math.max(1, Math.min(limit, 50));
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const pattern: string = `%${q}%`;
    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT t.id, t.title, t.artist, t.cover_path, l.content FROM lyrics l ' +
        'INNER JOIN tracks t ON t.id = l.track_id ' +
        'WHERE t.missing = 0 AND length(trim(l.content)) > 0 AND l.content LIKE ? ' +
        'ORDER BY t.title COLLATE NOCASE ASC LIMIT ?',
      [pattern, capped]);
    const out: LyricSearchHit[] = [];
    try {
      while (rs.goToNextRow()) {
        const hit = new LyricSearchHit();
        hit.trackId = readText(rs, rs.getColumnIndex('id'));
        hit.title = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('title')));
        hit.artist = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('artist')));
        hit.coverPath = readText(rs, rs.getColumnIndex('cover_path'));
        hit.snippet = LyricRepository.makeSnippet(readText(rs, rs.getColumnIndex('content')), q);
        out.push(hit);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private static makeSnippet(content: string, query: string): string {
    const flat: string = content
      .replace(/\[[^\]]*]/g, ' ')
      .replace(/<[^>]*>/g, ' ')
      .replace(/\s+/g, ' ')
      .trim();
    if (flat.length === 0) {
      return '';
    }
    const lower: string = flat.toLowerCase();
    const needle: string = query.toLowerCase();
    let at: number = lower.indexOf(needle);
    if (at < 0) {
      at = 0;
    }
    const start: number = Math.max(0, at - 18);
    const end: number = Math.min(flat.length, at + needle.length + 36);
    let snippet: string = flat.substring(start, end);
    if (start > 0) {
      snippet = `…${snippet}`;
    }
    if (end < flat.length) {
      snippet = `${snippet}…`;
    }
    return snippet;
  }
}
