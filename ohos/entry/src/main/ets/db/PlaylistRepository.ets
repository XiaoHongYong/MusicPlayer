import { relationalStore } from '@kit.ArkData';
import { Format } from '../common/Format';
import { MusicDatabase } from './MusicDatabase';
import { PlaylistInfo, Track } from '../model/Track';
import { SyncOutboxService } from '../sync/SyncOutboxService';

function readNumber(rs: relationalStore.ResultSet, index: number): number {
  if (index < 0 || rs.isColumnNull(index)) {
    return 0;
  }
  return rs.getLong(index);
}

function readText(rs: relationalStore.ResultSet, index: number): string {
  if (index < 0 || rs.isColumnNull(index)) {
    return '';
  }
  return rs.getString(index);
}

const TRACK_COLUMNS: string = 't.id, t.title, t.artist, t.album, t.album_artist, t.duration, ' +
  't.file_path, t.source_uri, t.sync_file_id, t.sync_cover_file_id, t.file_size, t.cover_path, ' +
  't.favorite, t.rating, t.play_count, t.last_played, t.added_at, t.track_no, t.missing';

export class PlaylistRepository {
  static async search(query: string, limit: number = 30): Promise<PlaylistInfo[]> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const pattern: string = `%${query}%`;
    const sql: string = 'SELECT p.id, p.name, p.created_at, p.updated_at, COUNT(pt.track_id) AS cnt, ' +
      "MAX(CASE WHEN t.cover_path <> '' THEN t.cover_path ELSE '' END) AS cover " +
      'FROM playlists p LEFT JOIN playlist_tracks pt ON p.id = pt.playlist_id ' +
      'LEFT JOIN tracks t ON pt.track_id = t.id WHERE p.name LIKE ? GROUP BY p.id ' +
      'ORDER BY p.updated_at DESC LIMIT ?';
    const rs: relationalStore.ResultSet = await store.querySql(sql, [pattern, limit]);
    const result: PlaylistInfo[] = [];
    try {
      while (rs.goToNextRow()) {
        const info = new PlaylistInfo();
        info.id = readText(rs, rs.getColumnIndex('id'));
        info.name = readText(rs, rs.getColumnIndex('name'));
        info.createdAt = readNumber(rs, rs.getColumnIndex('created_at'));
        info.updatedAt = readNumber(rs, rs.getColumnIndex('updated_at'));
        info.trackCount = readNumber(rs, rs.getColumnIndex('cnt'));
        info.coverPath = readText(rs, rs.getColumnIndex('cover'));
        result.push(info);
      }
    } finally {
      rs.close();
    }
    return result;
  }

  static async list(): Promise<PlaylistInfo[]> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const sql: string = 'SELECT p.id, p.name, p.created_at, p.updated_at, COUNT(pt.track_id) AS cnt, ' +
      "MAX(CASE WHEN t.cover_path <> '' THEN t.cover_path ELSE '' END) AS cover " +
      'FROM playlists p LEFT JOIN playlist_tracks pt ON p.id = pt.playlist_id ' +
      'LEFT JOIN tracks t ON pt.track_id = t.id GROUP BY p.id ' +
      'ORDER BY p.updated_at DESC';
    const rs: relationalStore.ResultSet = await store.querySql(sql);
    const result: PlaylistInfo[] = [];
    try {
      while (rs.goToNextRow()) {
        const info = new PlaylistInfo();
        info.id = readText(rs, rs.getColumnIndex('id'));
        info.name = readText(rs, rs.getColumnIndex('name'));
        info.createdAt = readNumber(rs, rs.getColumnIndex('created_at'));
        info.updatedAt = readNumber(rs, rs.getColumnIndex('updated_at'));
        info.trackCount = readNumber(rs, rs.getColumnIndex('cnt'));
        info.coverPath = readText(rs, rs.getColumnIndex('cover'));
        result.push(info);
      }
    } finally {
      rs.close();
    }
    return result;
  }

  static async get(id: string): Promise<PlaylistInfo | null> {
    const playlists: PlaylistInfo[] = await PlaylistRepository.list();
    for (const playlist of playlists) {
      if (playlist.id === id) {
        return playlist;
      }
    }
    return null;
  }

  static async create(name: string): Promise<PlaylistInfo> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const now: number = Date.now();
    const info = new PlaylistInfo();
    info.id = `playlist_${now}_${Math.floor(Math.random() * 10000)}`;
    info.name = name;
    info.createdAt = now;
    info.updatedAt = now;
    const values: relationalStore.ValuesBucket = {
      'id': info.id,
      'name': name,
      'created_at': now,
      'updated_at': now
    };
    await store.insert('playlists', values);
    // 入队后下次同步由桌面分配十进制 id 并 Merged 回写融合。
    await SyncOutboxService.enqueuePlaylistUpsert(info.id, name);
    return info;
  }

  /** 将本地临时歌单 id 融合为桌面 assigned_id（更新 playlists / playlist_tracks）。 */
  static async remapId(oldId: string, newId: string, name: string, updatedAt: number): Promise<void> {
    if (oldId.length === 0 || newId.length === 0 || oldId === newId) {
      await PlaylistRepository.upsertFromSync(newId, name, updatedAt);
      return;
    }
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const now: number = updatedAt > 0 ? updatedAt : Date.now();
    const oldInfo = await PlaylistRepository.get(oldId);
    store.beginTransaction();
    try {
      const createdAt = oldInfo !== null ? oldInfo.createdAt : now;
      await store.executeSql(
        'INSERT OR REPLACE INTO playlists (id, name, created_at, updated_at) VALUES (?, ?, ?, ?)',
        [newId, name, createdAt, now]);
      await store.executeSql(
        'INSERT OR IGNORE INTO playlist_tracks (playlist_id, track_id, sort_order, added_at) ' +
          'SELECT ?, track_id, sort_order, added_at FROM playlist_tracks WHERE playlist_id = ?',
        [newId, oldId]);
      await store.executeSql('DELETE FROM playlist_tracks WHERE playlist_id = ?', [oldId]);
      await store.executeSql('DELETE FROM playlists WHERE id = ?', [oldId]);
      store.commit();
    } catch (error) {
      store.rollBack();
      throw error as Error;
    }
    // 融合后把已有成员再推一次，覆盖「融合前用临时 id 入队被拒」的情况。
    const members: Track[] = await PlaylistRepository.tracks(newId);
    for (let i = 0; i < members.length; i++) {
      await SyncOutboxService.enqueuePlaylistTrackUpsert(newId, members[i].id, i);
    }
  }

  /** LAN Sync：用桌面十进制 playlist id 写入/覆盖歌单元数据。 */
  static async upsertFromSync(id: string, name: string, updatedAt: number): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const now: number = updatedAt > 0 ? updatedAt : Date.now();
    const existing: PlaylistInfo | null = await PlaylistRepository.get(id);
    if (existing) {
      await store.executeSql(
        'UPDATE playlists SET name = ?, updated_at = ? WHERE id = ?',
        [name, now, id]);
      return;
    }
    const values: relationalStore.ValuesBucket = {
      'id': id,
      'name': name,
      'created_at': now,
      'updated_at': now
    };
    await store.insert('playlists', values);
  }

  static async rename(id: string, name: string, fromSync: boolean = false): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('UPDATE playlists SET name = ?, updated_at = ? WHERE id = ?', [name, Date.now(), id]);
    if (!fromSync) {
      await SyncOutboxService.enqueuePlaylistUpsert(id, name);
    }
  }

  static async remove(id: string, fromSync: boolean = false): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('DELETE FROM playlist_tracks WHERE playlist_id = ?', [id]);
    await store.executeSql('DELETE FROM playlists WHERE id = ?', [id]);
    if (!fromSync) {
      await SyncOutboxService.enqueuePlaylistDelete(id);
    }
  }

  static async addTrack(playlistId: string, trackId: string, fromSync: boolean = false): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT COALESCE(MAX(sort_order) + 1, 0) AS next_order FROM playlist_tracks WHERE playlist_id = ?',
      [playlistId]);
    let nextOrder: number = 0;
    try {
      if (rs.goToNextRow()) {
        nextOrder = readNumber(rs, rs.getColumnIndex('next_order'));
      }
    } finally {
      rs.close();
    }
    await store.executeSql(
      'INSERT OR IGNORE INTO playlist_tracks (playlist_id, track_id, sort_order, added_at) VALUES (?, ?, ?, ?)',
      [playlistId, trackId, nextOrder, Date.now()]);
    await store.executeSql('UPDATE playlists SET updated_at = ? WHERE id = ?', [Date.now(), playlistId]);
    if (!fromSync) {
      await SyncOutboxService.enqueuePlaylistTrackUpsert(playlistId, trackId, nextOrder);
    }
  }

  static async removeTrack(playlistId: string, trackId: string, fromSync: boolean = false): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_id = ?', [playlistId, trackId]);
    await store.executeSql('UPDATE playlists SET updated_at = ? WHERE id = ?', [Date.now(), playlistId]);
    if (!fromSync) {
      await SyncOutboxService.enqueuePlaylistTrackDelete(playlistId, trackId);
    }
  }

  /** LAN Sync：按桌面顺序写入歌单曲目（INSERT OR REPLACE）。 */
  static async upsertTrackFromSync(playlistId: string, trackId: string, sortOrder: number,
    addedAt: number = 0): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const at: number = addedAt > 0 ? addedAt : Date.now();
    await store.executeSql(
      'INSERT OR REPLACE INTO playlist_tracks (playlist_id, track_id, sort_order, added_at) VALUES (?, ?, ?, ?)',
      [playlistId, trackId, sortOrder, at]);
    await store.executeSql('UPDATE playlists SET updated_at = ? WHERE id = ?', [at, playlistId]);
  }

  static async tracks(playlistId: string): Promise<Track[]> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM playlist_tracks pt ` +
      'JOIN tracks t ON pt.track_id = t.id WHERE pt.playlist_id = ? AND t.missing = 0 ' +
      'ORDER BY pt.sort_order ASC, pt.added_at ASC';
    const rs: relationalStore.ResultSet = await store.querySql(sql, [playlistId]);
    const result: Track[] = [];
    try {
      while (rs.goToNextRow()) {
        const track = new Track();
        track.id = readText(rs, rs.getColumnIndex('id'));
        track.title = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('title')));
        track.artist = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('artist')));
        track.album = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('album')));
        track.albumArtist = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('album_artist')));
        track.duration = readNumber(rs, rs.getColumnIndex('duration'));
        track.filePath = readText(rs, rs.getColumnIndex('file_path'));
        track.sourceUri = readText(rs, rs.getColumnIndex('source_uri'));
        const syncIdx: number = rs.getColumnIndex('sync_file_id');
        track.syncFileId = syncIdx >= 0 ? readText(rs, syncIdx) : '';
        const syncCoverIdx: number = rs.getColumnIndex('sync_cover_file_id');
        track.syncCoverFileId = syncCoverIdx >= 0 ? readText(rs, syncCoverIdx) : '';
        track.fileSize = readNumber(rs, rs.getColumnIndex('file_size'));
        track.coverPath = readText(rs, rs.getColumnIndex('cover_path'));
        track.favorite = readNumber(rs, rs.getColumnIndex('favorite')) === 1;
        track.rating = readNumber(rs, rs.getColumnIndex('rating'));
        track.playCount = readNumber(rs, rs.getColumnIndex('play_count'));
        track.lastPlayed = readNumber(rs, rs.getColumnIndex('last_played'));
        track.addedAt = readNumber(rs, rs.getColumnIndex('added_at'));
        track.trackNo = readNumber(rs, rs.getColumnIndex('track_no'));
        result.push(track);
      }
    } finally {
      rs.close();
    }
    return result;
  }

  static async moveTrack(playlistId: string, trackId: string, delta: number,
    fromSync: boolean = false): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT track_id FROM playlist_tracks WHERE playlist_id = ? ORDER BY sort_order ASC, added_at ASC',
      [playlistId]);
    const ids: string[] = [];
    try {
      while (rs.goToNextRow()) {
        ids.push(readText(rs, rs.getColumnIndex('track_id')));
      }
    } finally {
      rs.close();
    }
    const from: number = ids.indexOf(trackId);
    const to: number = from + delta;
    if (from < 0 || to < 0 || to >= ids.length) {
      return;
    }
    const moved: string = ids[from];
    ids[from] = ids[to];
    ids[to] = moved;
    store.beginTransaction();
    try {
      for (let i = 0; i < ids.length; i++) {
        await store.executeSql(
          'UPDATE playlist_tracks SET sort_order = ? WHERE playlist_id = ? AND track_id = ?',
          [i, playlistId, ids[i]]);
      }
      await store.executeSql(
        'UPDATE playlists SET updated_at = ? WHERE id = ?', [Date.now(), playlistId]);
      store.commit();
    } catch (error) {
      store.rollBack();
      throw error as Error;
    }
    if (!fromSync) {
      for (let i = 0; i < ids.length; i++) {
        await SyncOutboxService.enqueuePlaylistTrackUpsert(playlistId, ids[i], i);
      }
    }
  }
}
