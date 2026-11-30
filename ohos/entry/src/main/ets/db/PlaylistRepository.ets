import { relationalStore } from '@kit.ArkData';
import { Format } from '../common/Format';
import { MusicDatabase } from './MusicDatabase';
import { PlaylistInfo, Track } from '../model/Track';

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
  't.file_path, t.source_uri, t.sync_file_id, t.file_size, t.cover_path, t.favorite, t.rating, ' +
  't.play_count, t.last_played, t.added_at, t.track_no, t.missing';

export class PlaylistRepository {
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
    return info;
  }

  static async rename(id: string, name: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('UPDATE playlists SET name = ?, updated_at = ? WHERE id = ?', [name, Date.now(), id]);
  }

  static async remove(id: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('DELETE FROM playlist_tracks WHERE playlist_id = ?', [id]);
    await store.executeSql('DELETE FROM playlists WHERE id = ?', [id]);
  }

  static async addTrack(playlistId: string, trackId: string): Promise<void> {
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
  }

  static async removeTrack(playlistId: string, trackId: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_id = ?', [playlistId, trackId]);
    await store.executeSql('UPDATE playlists SET updated_at = ? WHERE id = ?', [Date.now(), playlistId]);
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

  static async moveTrack(playlistId: string, trackId: string, delta: number): Promise<void> {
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
      store.commit();
    } catch (error) {
      store.rollBack();
      throw error as Error;
    }
  }
}
