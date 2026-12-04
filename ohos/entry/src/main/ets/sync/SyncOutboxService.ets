import { Logger } from '../common/Logger';
import { MusicDatabase } from '../db/MusicDatabase';
import { relationalStore } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import lansync from 'liblansync.so';

const TAG = 'SyncOutboxService';
const MAX_LYRICS_BYTES = 256 * 1024;
/** 封面原始字节上限（Base64 约 ×4/3）；过大不入队，避免撑爆 Change payload。 */
const MAX_COVER_BYTES = 512 * 1024;

export class OutboxEntry {
  operationId: string = '';
  collection: string = '';
  entityId: string = '';
  op: string = 'upsert';
  payloadJson: string = '';
  nodeTime: number = 0;
}

/**
 * 手机→电脑待推送变更（SQLite 持久化）。
 * syncOnce 前 flush 进 Rust MemoryOutbox；成功后删除已刷条目。
 * 仅桌面同步下来的十进制 id 可回写；手机本地 playlist_* 不入队。
 * 支持：收藏/评分/歌单/历史/用户歌词与偏移/在线下载封面。
 */
export class SyncOutboxService {
  static isDesktopId(id: string): boolean {
    if (id.length === 0) {
      return false;
    }
    for (let i = 0; i < id.length; i++) {
      const c = id.charCodeAt(i);
      if (c < 48 || c > 57) {
        return false;
      }
    }
    return true;
  }

  /** @deprecated 使用 isDesktopId */
  static isDesktopTrackId(trackId: string): boolean {
    return SyncOutboxService.isDesktopId(trackId);
  }

  private static newOperationId(): string {
    const hex = '0123456789abcdef';
    let out = '';
    for (let i = 0; i < 36; i++) {
      if (i === 8 || i === 13 || i === 18 || i === 23) {
        out += '-';
      } else if (i === 14) {
        out += '4';
      } else if (i === 19) {
        out += hex.charAt((Math.floor(Math.random() * 4) + 8));
      } else {
        out += hex.charAt(Math.floor(Math.random() * 16));
      }
    }
    return out;
  }

  private static escapeJson(value: string): string {
    let out = '';
    for (let i = 0; i < value.length; i++) {
      const ch = value.charAt(i);
      const code = value.charCodeAt(i);
      if (ch === '\\') {
        out += '\\\\';
      } else if (ch === '"') {
        out += '\\"';
      } else if (ch === '\n') {
        out += '\\n';
      } else if (ch === '\r') {
        out += '\\r';
      } else if (ch === '\t') {
        out += '\\t';
      } else if (code < 0x20) {
        const hex = code.toString(16);
        out += `\\u${'0000'.substring(hex.length)}${hex}`;
      } else {
        out += ch;
      }
    }
    return out;
  }

  private static async replaceEntity(collection: string, entityId: string, op: string,
    payloadJson: string): Promise<void> {
    const store = MusicDatabase.storeOrThrow();
    await store.executeSql(
      'DELETE FROM sync_outbox WHERE collection = ? AND entity_id = ?', [collection, entityId]);
    const operationId = SyncOutboxService.newOperationId();
    const now = Date.now();
    const values: relationalStore.ValuesBucket = {
      'operation_id': operationId,
      'collection': collection,
      'entity_id': entityId,
      'op': op,
      'payload_json': payloadJson,
      'node_time': now,
      'created_at': now
    };
    await store.insert('sync_outbox', values);
    Logger.info(TAG, `queued ${collection} ${op} entity=${entityId}`);
  }

  static async enqueueFavorite(trackId: string, favorite: boolean): Promise<void> {
    if (!SyncOutboxService.isDesktopId(trackId)) {
      return;
    }
    if (favorite) {
      await SyncOutboxService.replaceEntity(
        'music_favorites', trackId, 'upsert', '{"favorite":true}');
    } else {
      await SyncOutboxService.replaceEntity(
        'music_favorites', trackId, 'delete', '');
    }
  }

  static async enqueueRating(trackId: string, rating: number): Promise<void> {
    if (!SyncOutboxService.isDesktopId(trackId)) {
      return;
    }
    let stars = rating;
    if (stars < 0) {
      stars = 0;
    }
    if (stars > 5) {
      stars = 5;
    }
    if (stars <= 0) {
      await SyncOutboxService.replaceEntity('music_ratings', trackId, 'delete', '');
      return;
    }
    await SyncOutboxService.replaceEntity(
      'music_ratings', trackId, 'upsert', `{"rating":${stars}}`);
  }

  static async enqueuePlaylistUpsert(playlistId: string, name: string): Promise<void> {
    if (playlistId.length === 0) {
      return;
    }
    // 桌面十进制 id 走改名；playlist_* 等本地 id 走新建融合。
    const payload =
      `{"name":"${SyncOutboxService.escapeJson(name)}","client_id":"${SyncOutboxService.escapeJson(playlistId)}","deleted":false}`;
    await SyncOutboxService.replaceEntity('music_playlists', playlistId, 'upsert', payload);
  }

  static async enqueuePlaylistDelete(playlistId: string): Promise<void> {
    if (playlistId.length === 0) {
      return;
    }
    await SyncOutboxService.replaceEntity('music_playlists', playlistId, 'delete', '');
  }

  static async enqueuePlaylistTrackUpsert(playlistId: string, trackId: string,
    position: number): Promise<void> {
    if (!SyncOutboxService.isDesktopId(playlistId) || !SyncOutboxService.isDesktopId(trackId)) {
      return;
    }
    const entityId = `${playlistId}:${trackId}`;
    const payload =
      `{"playlist_id":"${playlistId}","track_id":"${trackId}","position":${position},"deleted":false}`;
    await SyncOutboxService.replaceEntity('music_playlist_tracks', entityId, 'upsert', payload);
  }

  static async enqueuePlaylistTrackDelete(playlistId: string, trackId: string): Promise<void> {
    if (!SyncOutboxService.isDesktopId(playlistId) || !SyncOutboxService.isDesktopId(trackId)) {
      return;
    }
    const entityId = `${playlistId}:${trackId}`;
    await SyncOutboxService.replaceEntity('music_playlist_tracks', entityId, 'delete', '');
  }

  static async enqueuePlayHistory(trackId: string, playedAtMs: number): Promise<void> {
    if (!SyncOutboxService.isDesktopId(trackId) || playedAtMs <= 0) {
      return;
    }
    const entityId = `${trackId}:${playedAtMs}`;
    const payload = `{"track_id":"${trackId}","played_at":${playedAtMs},"deleted":false}`;
    await SyncOutboxService.replaceEntity('music_play_history', entityId, 'upsert', payload);
  }

  static async enqueueLyricsUpsert(trackId: string, content: string, source: string,
    offsetMs: number = 0): Promise<void> {
    if (!SyncOutboxService.isDesktopId(trackId)) {
      return;
    }
    if (content.length === 0 || content.length > MAX_LYRICS_BYTES) {
      return;
    }
    // 同步下来的歌词不回写；仅用户导入/在线下载。
    if (source === 'sync' || source === 'none') {
      return;
    }
    const src = source.length > 0 ? source : 'lrc';
    const payload =
      `{"track_id":"${trackId}","content":"${SyncOutboxService.escapeJson(content)}",` +
        `"source":"${SyncOutboxService.escapeJson(src)}","offset_ms":${offsetMs},"deleted":false}`;
    await SyncOutboxService.replaceEntity('music_lyrics', trackId, 'upsert', payload);
  }

  static async enqueueLyricsDelete(trackId: string): Promise<void> {
    if (!SyncOutboxService.isDesktopId(trackId)) {
      return;
    }
    await SyncOutboxService.replaceEntity('music_lyrics', trackId, 'delete', '');
  }

  /**
   * 手机在线下载的封面回传桌面（旁路图，不写内嵌）。
   * @param ext 含点后缀，如 `.jpg`；非法时按 `.jpg`。
   */
  static async enqueueCoverUpsert(trackId: string, bytes: Uint8Array, ext: string): Promise<void> {
    if (!SyncOutboxService.isDesktopId(trackId)) {
      return;
    }
    if (bytes.length === 0 || bytes.length > MAX_COVER_BYTES) {
      Logger.warn(TAG,
        `skip cover upsert track=${trackId} size=${bytes.length} (max=${MAX_COVER_BYTES})`);
      return;
    }
    let safeExt = '.jpg';
    if (ext === '.jpg' || ext === '.jpeg' || ext === '.png' || ext === '.gif' || ext === '.bmp') {
      safeExt = ext === '.jpeg' ? '.jpg' : ext;
    }
    const helper = new util.Base64Helper();
    const contentB64: string = helper.encodeToStringSync(bytes);
    if (contentB64.length === 0) {
      return;
    }
    const payload =
      `{"track_id":"${trackId}","content_b64":"${contentB64}",` +
        `"ext":"${safeExt}","source":"online","deleted":false}`;
    await SyncOutboxService.replaceEntity('music_covers', trackId, 'upsert', payload);
  }

  static async listPending(limit: number = 200): Promise<OutboxEntry[]> {
    const store = MusicDatabase.storeOrThrow();
    const cap = limit > 0 ? limit : 200;
    const rs = await store.querySql(
      'SELECT operation_id, collection, entity_id, op, payload_json, node_time ' +
        'FROM sync_outbox ORDER BY created_at ASC LIMIT ?',
      [cap]);
    const result: OutboxEntry[] = [];
    try {
      while (rs.goToNextRow()) {
        const entry = new OutboxEntry();
        entry.operationId = rs.getString(rs.getColumnIndex('operation_id'));
        entry.collection = rs.getString(rs.getColumnIndex('collection'));
        entry.entityId = rs.getString(rs.getColumnIndex('entity_id'));
        entry.op = rs.getString(rs.getColumnIndex('op'));
        entry.payloadJson = rs.isColumnNull(rs.getColumnIndex('payload_json')) ?
          '' : rs.getString(rs.getColumnIndex('payload_json'));
        entry.nodeTime = rs.getLong(rs.getColumnIndex('node_time'));
        result.push(entry);
      }
    } finally {
      rs.close();
    }
    return result;
  }

  static async countPending(): Promise<number> {
    const store = MusicDatabase.storeOrThrow();
    const rs = await store.querySql('SELECT COUNT(*) AS cnt FROM sync_outbox', []);
    let count = 0;
    try {
      if (rs.goToNextRow()) {
        count = rs.getLong(rs.getColumnIndex('cnt'));
      }
    } finally {
      rs.close();
    }
    return count;
  }

  private static toChangesJson(entries: OutboxEntry[]): string {
    const parts: string[] = [];
    for (let i = 0; i < entries.length; i++) {
      const e = entries[i];
      const payload = e.op === 'delete' || e.payloadJson.length === 0 ? 'null' : e.payloadJson;
      parts.push(
        `{"operation_id":"${e.operationId}","collection":"${e.collection}",` +
          `"entity_id":"${SyncOutboxService.escapeJson(e.entityId)}","op":"${e.op}",` +
          `"payload":${payload},"node_time":${e.nodeTime}}`);
    }
    return `[${parts.join(',')}]`;
  }

  /**
   * 把 SQLite outbox 刷进 native MemoryOutbox。
   * 返回已刷 operation_id；调用方在 syncOnce 成功后 clearFlushed。
   */
  static async flushToNative(): Promise<string[]> {
    const pending = await SyncOutboxService.listPending(500);
    if (pending.length === 0) {
      return [];
    }
    const json = SyncOutboxService.toChangesJson(pending);
    const n = lansync.enqueueChanges(json);
    const err = lansync.lastError();
    if (n < 0) {
      Logger.error(TAG, `enqueueChanges failed rc=${n} err=${err}`);
      return [];
    }
    Logger.info(TAG, `flushed ${pending.length} changes to native (rc=${n})`);
    const ids: string[] = [];
    for (let i = 0; i < pending.length; i++) {
      ids.push(pending[i].operationId);
    }
    return ids;
  }

  static async clearFlushed(operationIds: string[]): Promise<void> {
    if (operationIds.length === 0) {
      return;
    }
    const store = MusicDatabase.storeOrThrow();
    const batchSize = 100;
    for (let start = 0; start < operationIds.length; start += batchSize) {
      const batch = operationIds.slice(start, start + batchSize);
      const placeholders: string[] = [];
      const args: Array<relationalStore.ValueType> = [];
      for (let i = 0; i < batch.length; i++) {
        placeholders.push('?');
        args.push(batch[i]);
      }
      await store.executeSql(
        `DELETE FROM sync_outbox WHERE operation_id IN (${placeholders.join(',')})`, args);
    }
  }
}
