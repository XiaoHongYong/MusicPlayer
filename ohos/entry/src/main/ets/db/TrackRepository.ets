import { relationalStore } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Format } from '../common/Format';
import { Track, AlbumInfo, ArtistInfo, TrackSort, PlayHistoryEntry, PlayHistoryDay } from '../model/Track';
import { SyncOutboxService } from '../sync/SyncOutboxService';
import { MusicDatabase } from './MusicDatabase';

const TRACK_COLUMNS: string = 'id, title, artist, album, album_artist, duration, file_path, ' +
  'source_uri, sync_file_id, sync_cover_file_id, file_size, cover_path, favorite, rating, ' +
  'play_count, last_played, added_at, track_no, missing';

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

/**
 * 歌曲表的读写。查询全部走索引列，避免把十万首歌曲一次性读进内存。
 */
export class TrackRepository {
  private static readTrack(rs: relationalStore.ResultSet): Track {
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
    track.missing = readNumber(rs, rs.getColumnIndex('missing')) === 1;
    return track;
  }

  private static async queryTracks(sql: string, args: Array<relationalStore.ValueType>): Promise<Track[]> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(sql, args);
    const result: Track[] = [];
    try {
      while (rs.goToNextRow()) {
        result.push(TrackRepository.readTrack(rs));
      }
    } finally {
      rs.close();
    }
    return result;
  }

  private static orderBy(sort: TrackSort): string {
    switch (sort) {
      case TrackSort.ADDED:
        return 'added_at DESC';
      case TrackSort.ARTIST:
        return 'artist COLLATE NOCASE ASC, album COLLATE NOCASE ASC, track_no ASC, title COLLATE NOCASE ASC';
      case TrackSort.ALBUM:
        return 'album COLLATE NOCASE ASC, track_no ASC, title COLLATE NOCASE ASC';
      default:
        return 'title COLLATE NOCASE ASC';
    }
  }

  static async page(offset: number, limit: number, sort: TrackSort): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 ORDER BY ` +
      `${TrackRepository.orderBy(sort)} LIMIT ? OFFSET ?`;
    return TrackRepository.queryTracks(sql, [limit, offset]);
  }

  static async count(): Promise<number> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql('SELECT COUNT(*) AS cnt FROM tracks WHERE missing = 0');
    let count: number = 0;
    try {
      if (rs.goToNextRow()) {
        count = readNumber(rs, rs.getColumnIndex('cnt'));
      }
    } finally {
      rs.close();
    }
    return count;
  }

  static async all(): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 ORDER BY ` +
      'artist COLLATE NOCASE ASC, album COLLATE NOCASE ASC, track_no ASC';
    return TrackRepository.queryTracks(sql, []);
  }

  static async favorites(): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 AND favorite = 1 ` +
      'ORDER BY title COLLATE NOCASE ASC';
    return TrackRepository.queryTracks(sql, []);
  }

  /** 评分筛选：rating >= minStars（1–5）。 */
  static async byMinRating(minStars: number): Promise<Track[]> {
    let min = minStars;
    if (min < 1) {
      min = 1;
    }
    if (min > 5) {
      min = 5;
    }
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 AND rating >= ? ` +
      'ORDER BY rating DESC, title COLLATE NOCASE ASC';
    return TrackRepository.queryTracks(sql, [min]);
  }

  static async recentlyPlayed(limit: number): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 AND last_played > 0 ` +
      'ORDER BY last_played DESC LIMIT ?';
    return TrackRepository.queryTracks(sql, [limit]);
  }

  static async recentlyAdded(limit: number): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 ORDER BY added_at DESC LIMIT ?`;
    return TrackRepository.queryTracks(sql, [limit]);
  }

  /** 最近播放记录（含同一首歌多次），按 played_at 倒序。 */
  static async playHistory(limit: number): Promise<PlayHistoryEntry[]> {
    const capped: number = Math.max(1, Math.min(limit, 1000));
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const querySql: string =
      'SELECT h.id AS history_id, h.played_at AS history_played_at, ' +
      't.id, t.title, t.artist, t.album, t.album_artist, t.duration, t.file_path, ' +
      't.source_uri, t.sync_file_id, t.sync_cover_file_id, t.file_size, t.cover_path, ' +
      't.favorite, t.rating, t.play_count, t.last_played, t.added_at, t.track_no, t.missing ' +
      'FROM play_history h INNER JOIN tracks t ON t.id = h.track_id ' +
      'WHERE t.missing = 0 ORDER BY h.played_at DESC LIMIT ?';
    const rs: relationalStore.ResultSet = await store.querySql(querySql, [capped]);
    const out: PlayHistoryEntry[] = [];
    try {
      while (rs.goToNextRow()) {
        const entry = new PlayHistoryEntry();
        entry.id = readNumber(rs, rs.getColumnIndex('history_id'));
        entry.playedAt = readNumber(rs, rs.getColumnIndex('history_played_at'));
        entry.track = TrackRepository.readTrack(rs);
        out.push(entry);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 按自然日分组的播放历史（用于历史页）。 */
  static async playHistoryByDay(limit: number): Promise<PlayHistoryDay[]> {
    const rows: PlayHistoryEntry[] = await TrackRepository.playHistory(limit);
    const days: PlayHistoryDay[] = [];
    const indexByKey: Map<string, PlayHistoryDay> = new Map<string, PlayHistoryDay>();
    const now = new Date();
    const todayKey: string = TrackRepository.dayKey(now);
    const yest = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
    const yesterdayKey: string = TrackRepository.dayKey(yest);
    for (const row of rows) {
      const d = new Date(row.playedAt);
      const key: string = TrackRepository.dayKey(d);
      let day: PlayHistoryDay | undefined = indexByKey.get(key);
      if (!day) {
        day = new PlayHistoryDay();
        day.dateKey = key;
        if (key === todayKey) {
          day.label = '今天';
        } else if (key === yesterdayKey) {
          day.label = '昨天';
        } else {
          day.label = `${d.getFullYear()}-${TrackRepository.pad2(d.getMonth() + 1)}-${TrackRepository.pad2(d.getDate())}`;
        }
        indexByKey.set(key, day);
        days.push(day);
      }
      day.entries.push(row);
    }
    return days;
  }

  /** 按播放次数排序；sinceMs>0 时按该时间后的历史次数优先。 */
  static async mostPlayed(limit: number, sinceMs: number = 0): Promise<Track[]> {
    const capped: number = Math.max(1, Math.min(limit, 100));
    if (sinceMs > 0) {
      const sql: string =
        `SELECT ${TRACK_COLUMNS}, ` +
        '(SELECT COUNT(1) FROM play_history h WHERE h.track_id = tracks.id AND h.played_at >= ?) AS recent_count ' +
        'FROM tracks WHERE missing = 0 AND ' +
        'EXISTS (SELECT 1 FROM play_history h WHERE h.track_id = tracks.id AND h.played_at >= ?) ' +
        'ORDER BY recent_count DESC, play_count DESC, title COLLATE NOCASE ASC LIMIT ?';
      return TrackRepository.queryTracks(sql, [sinceMs, sinceMs, capped]);
    }
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 AND play_count > 0 ` +
      'ORDER BY play_count DESC, title COLLATE NOCASE ASC LIMIT ?';
    return TrackRepository.queryTracks(sql, [capped]);
  }

  /** 最常播放专辑（按专辑内曲目 play_count 合计）。 */
  static async mostPlayedAlbums(limit: number): Promise<AlbumInfo[]> {
    const capped: number = Math.max(1, Math.min(limit, 50));
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const sql: string =
      'SELECT album, MAX(album_artist) AS album_artist, COUNT(*) AS cnt, ' +
      "MAX(CASE WHEN cover_path <> '' THEN cover_path ELSE '' END) AS cover, SUM(duration) AS total, " +
      'SUM(play_count) AS plays FROM tracks WHERE missing = 0 AND album <> \'\' AND play_count > 0 ' +
      'GROUP BY album ORDER BY plays DESC, album COLLATE NOCASE ASC LIMIT ?';
    const rs: relationalStore.ResultSet = await store.querySql(sql, [capped]);
    return TrackRepository.readAlbums(rs);
  }

  private static dayKey(d: Date): string {
    return `${d.getFullYear()}-${TrackRepository.pad2(d.getMonth() + 1)}-${TrackRepository.pad2(d.getDate())}`;
  }

  private static pad2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  static async search(query: string, limit: number): Promise<Track[]> {
    const pattern: string = `%${query}%`;
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 AND ` +
      '(title LIKE ? OR artist LIKE ? OR album LIKE ? OR album_artist LIKE ?) ' +
      'ORDER BY title COLLATE NOCASE ASC LIMIT ?';
    return TrackRepository.queryTracks(sql, [pattern, pattern, pattern, pattern, limit]);
  }

  static async getById(id: string): Promise<Track | null> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE id = ? LIMIT 1`;
    const tracks: Track[] = await TrackRepository.queryTracks(sql, [id]);
    return tracks.length > 0 ? tracks[0] : null;
  }

  static async getByIds(ids: string[]): Promise<Track[]> {
    if (ids.length === 0) {
      return [];
    }
    const byId: Map<string, Track> = new Map<string, Track>();
    // SQLite 的绑定变量数量有上限，按批查询后再按原顺序组装。
    const batchSize: number = 400;
    for (let start = 0; start < ids.length; start += batchSize) {
      const batch: string[] = ids.slice(start, start + batchSize);
      const placeholders: string[] = [];
      const args: Array<relationalStore.ValueType> = [];
      for (const id of batch) {
        placeholders.push('?');
        args.push(id);
      }
      const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE id IN (${placeholders.join(',')})`;
      const found: Track[] = await TrackRepository.queryTracks(sql, args);
      for (const track of found) {
        byId.set(track.id, track);
      }
    }
    const ordered: Track[] = [];
    for (const id of ids) {
      const track: Track | undefined = byId.get(id);
      if (track !== undefined) {
        ordered.push(track);
      }
    }
    return ordered;
  }

  static async insert(track: Track): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = {
      'id': track.id,
      'title': track.title,
      'artist': track.artist,
      'album': track.album,
      'album_artist': track.albumArtist,
      'duration': track.duration,
      'file_path': track.filePath,
      'source_uri': track.sourceUri,
      'sync_file_id': track.syncFileId,
      'sync_cover_file_id': track.syncCoverFileId,
      'file_size': track.fileSize,
      'cover_path': track.coverPath,
      'favorite': track.favorite ? 1 : 0,
      'rating': track.rating,
      'play_count': track.playCount,
      'last_played': track.lastPlayed,
      'added_at': track.addedAt,
      'track_no': track.trackNo,
      'missing': track.missing ? 1 : 0
    };
    await store.insert('tracks', values);
  }

  /** LAN Sync 写入：按 id 覆盖元数据；保留已有本地 file_path / cover / favorite。 */
  static async upsertFromSync(track: Track): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const existing = await TrackRepository.getById(track.id);
    if (existing) {
      const values: relationalStore.ValuesBucket = {
        'title': track.title,
        'artist': track.artist,
        'album': track.album,
        'album_artist': track.albumArtist,
        'duration': track.duration,
        'source_uri': track.sourceUri.length > 0 ? track.sourceUri : existing.sourceUri,
        'sync_file_id': track.syncFileId.length > 0 ? track.syncFileId : existing.syncFileId,
        // 快照里有 cover_file_id 则写入；缺省为空串表示桌面无外置封面。
        'sync_cover_file_id': track.syncCoverFileId,
        'file_size': track.fileSize > 0 ? track.fileSize : existing.fileSize,
        'rating': track.rating,
        'play_count': track.playCount > existing.playCount ? track.playCount : existing.playCount,
        'added_at': track.addedAt > 0 ? track.addedAt : existing.addedAt,
        'track_no': track.trackNo,
        // 服务端标记删除 → missing；否则若仍待下载（有 sync_file_id、无本地文件）则清 missing，
        // 避免「点播时空路径被标 missing」后永远进不了下载队列。
        'missing': track.missing ? 1 :
          (existing.filePath.length > 0 || track.filePath.length > 0 ||
            track.syncFileId.length > 0 || existing.syncFileId.length > 0
            ? 0
            : (existing.missing ? 1 : 0))
      };
      // 已有本地文件时不覆盖路径；服务端删除则清空路径并删沙箱文件。
      if (track.missing) {
        values['file_path'] = '';
        values['cover_path'] = '';
      } else if (existing.filePath.length === 0 && track.filePath.length > 0) {
        values['file_path'] = track.filePath;
      }
      const predicates = new relationalStore.RdbPredicates('tracks');
      predicates.equalTo('id', track.id);
      await store.update(values, predicates);
      if (track.missing) {
        await TrackRepository.tryUnlinkShared(existing.filePath, track.id);
        await TrackRepository.tryUnlinkShared(existing.coverPath, track.id);
      }
      return;
    }
    await TrackRepository.insert(track);
  }

  /** 待下载音频：有 sync_file_id 且尚无本地 file_path（含曾被误标 missing 的项）。 */
  static async listPendingFileDownloads(limit: number): Promise<Track[]> {
    const cap: number = limit > 0 ? limit : 50;
    return TrackRepository.queryTracks(
      `SELECT ${TRACK_COLUMNS} FROM tracks WHERE sync_file_id != '' AND ` +
        `(file_path IS NULL OR file_path = '') ORDER BY added_at DESC LIMIT ?`,
      [cap]);
  }

  static async countPendingFileDownloads(): Promise<number> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      `SELECT COUNT(*) AS cnt FROM tracks WHERE sync_file_id != '' AND ` +
        `(file_path IS NULL OR file_path = '')`,
      []);
    let count: number = 0;
    try {
      if (rs.goToNextRow()) {
        count = readNumber(rs, rs.getColumnIndex('cnt'));
      }
    } finally {
      rs.close();
    }
    return count;
  }

  /** 待下载目录封面：有 sync_cover_file_id 且尚无本地 cover_path。 */
  static async listPendingCoverDownloads(limit: number): Promise<Track[]> {
    const cap: number = limit > 0 ? limit : 50;
    return TrackRepository.queryTracks(
      `SELECT ${TRACK_COLUMNS} FROM tracks WHERE sync_cover_file_id != '' AND ` +
        `(cover_path IS NULL OR cover_path = '') ORDER BY added_at DESC LIMIT ?`,
      [cap]);
  }

  static async countPendingCoverDownloads(): Promise<number> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      `SELECT COUNT(*) AS cnt FROM tracks WHERE sync_cover_file_id != '' AND ` +
        `(cover_path IS NULL OR cover_path = '')`,
      []);
    let count: number = 0;
    try {
      if (rs.goToNextRow()) {
        count = readNumber(rs, rs.getColumnIndex('cnt'));
      }
    } finally {
      rs.close();
    }
    return count;
  }

  static async setFilePath(id: string, filePath: string, fileSize: number = 0): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = {
      'file_path': filePath,
      'missing': 0
    };
    if (fileSize > 0) {
      values['file_size'] = fileSize;
    }
    const predicates = new relationalStore.RdbPredicates('tracks');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
  }

  static async setCoverPath(id: string, coverPath: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = { 'cover_path': coverPath };
    const predicates = new relationalStore.RdbPredicates('tracks');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
  }

  static async setFavorite(id: string, favorite: boolean, fromSync: boolean = false): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = { 'favorite': favorite ? 1 : 0 };
    const predicates = new relationalStore.RdbPredicates('tracks');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
    if (!fromSync) {
      await SyncOutboxService.enqueueFavorite(id, favorite);
    }
  }

  static async setRating(id: string, rating: number, fromSync: boolean = false): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = { 'rating': rating };
    // 与桌面约定对齐：评分 ≥4 视为收藏。
    if (rating >= 4) {
      values['favorite'] = 1;
    }
    const predicates = new relationalStore.RdbPredicates('tracks');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
    if (!fromSync) {
      await SyncOutboxService.enqueueRating(id, rating);
      if (rating >= 4) {
        await SyncOutboxService.enqueueFavorite(id, true);
      }
    }
  }

  static async recordPlay(id: string, playedAt: number): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql(
      'UPDATE tracks SET play_count = play_count + 1, last_played = ? WHERE id = ?', [playedAt, id]);
    await store.executeSql(
      'INSERT INTO play_history (track_id, played_at, duration_played) VALUES (?, ?, 0)', [id, playedAt]);
    await SyncOutboxService.enqueuePlayHistory(id, playedAt);
  }

  /**
   * LAN Sync 写入播放历史：幂等（同 track_id + played_at 不重复）；
   * 只抬升 last_played，不累加 play_count（桌面 play_count 已在 tracks 快照里）。
   */
  static async upsertPlayHistoryFromSync(trackId: string, playedAtMs: number): Promise<void> {
    if (trackId.length === 0 || playedAtMs <= 0) {
      return;
    }
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT id FROM play_history WHERE track_id = ? AND played_at = ? LIMIT 1',
      [trackId, playedAtMs]);
    let exists = false;
    try {
      exists = rs.goToNextRow();
    } finally {
      rs.close();
    }
    if (!exists) {
      await store.executeSql(
        'INSERT INTO play_history (track_id, played_at, duration_played) VALUES (?, ?, 0)',
        [trackId, playedAtMs]);
    }
    await store.executeSql(
      'UPDATE tracks SET last_played = CASE WHEN last_played < ? THEN ? ELSE last_played END WHERE id = ?',
      [playedAtMs, playedAtMs, trackId]);
  }

  static async setMissing(id: string): Promise<void> {
    const existing = await TrackRepository.getById(id);
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = {
      'missing': 1,
      'file_path': '',
      'cover_path': ''
    };
    const predicates = new relationalStore.RdbPredicates('tracks');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
    // 电脑已删曲：清理沙箱内音频与封面；若其它曲目仍引用同一路径则保留。
    if (existing !== null) {
      await TrackRepository.tryUnlinkShared(existing.filePath, id);
      await TrackRepository.tryUnlinkShared(existing.coverPath, id);
    }
  }

  /** 仅当没有其它曲目仍引用该路径时才删除文件。 */
  private static async tryUnlinkShared(path: string, excludeId: string): Promise<void> {
    if (path.length === 0) {
      return;
    }
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const rs: relationalStore.ResultSet = await store.querySql(
      `SELECT COUNT(*) AS cnt FROM tracks WHERE file_path = ? AND id != ?`,
      [path, excludeId]);
    let refs = 0;
    try {
      if (rs.goToNextRow()) {
        refs = readNumber(rs, rs.getColumnIndex('cnt'));
      }
    } finally {
      rs.close();
    }
    if (refs > 0) {
      return;
    }
    const coverRs: relationalStore.ResultSet = await store.querySql(
      `SELECT COUNT(*) AS cnt FROM tracks WHERE cover_path = ? AND id != ?`,
      [path, excludeId]);
    try {
      if (coverRs.goToNextRow()) {
        refs = readNumber(coverRs, coverRs.getColumnIndex('cnt'));
      }
    } finally {
      coverRs.close();
    }
    if (refs > 0) {
      return;
    }
    try {
      fs.unlinkSync(path);
    } catch (_e) {
      // ignore
    }
  }

  static async remove(id: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql('DELETE FROM tracks WHERE id = ?', [id]);
    await store.executeSql('DELETE FROM playlist_tracks WHERE track_id = ?', [id]);
  }

  static async findDuplicate(sourceUri: string, fileSize: number, title: string, artist: string): Promise<Track | null> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    let rs: relationalStore.ResultSet = await store.querySql(
      `SELECT ${TRACK_COLUMNS} FROM tracks WHERE source_uri = ? AND source_uri <> '' LIMIT 1`, [sourceUri]);
    try {
      if (rs.goToNextRow()) {
        return TrackRepository.readTrack(rs);
      }
    } finally {
      rs.close();
    }
    rs = await store.querySql(
      `SELECT ${TRACK_COLUMNS} FROM tracks WHERE file_size = ? AND title = ? AND artist = ? LIMIT 1`,
      [fileSize, title, artist]);
    try {
      if (rs.goToNextRow()) {
        return TrackRepository.readTrack(rs);
      }
    } finally {
      rs.close();
    }
    return null;
  }

  static async searchAlbums(query: string, limit: number): Promise<AlbumInfo[]> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const pattern: string = `%${query}%`;
    const sql: string = 'SELECT album, MAX(album_artist) AS album_artist, COUNT(*) AS cnt, ' +
      "MAX(CASE WHEN cover_path <> '' THEN cover_path ELSE '' END) AS cover, SUM(duration) AS total " +
      "FROM tracks WHERE missing = 0 AND album <> '' AND album LIKE ? " +
      'GROUP BY album ORDER BY album COLLATE NOCASE ASC LIMIT ?';
    const rs: relationalStore.ResultSet = await store.querySql(sql, [pattern, limit]);
    return TrackRepository.readAlbums(rs);
  }

  static async searchArtists(query: string, limit: number): Promise<ArtistInfo[]> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const pattern: string = `%${query}%`;
    const sql: string = 'SELECT artist, COUNT(*) AS cnt, ' +
      "MAX(CASE WHEN cover_path <> '' THEN cover_path ELSE '' END) AS cover " +
      "FROM tracks WHERE missing = 0 AND artist <> '' AND artist LIKE ? " +
      'GROUP BY artist ORDER BY artist COLLATE NOCASE ASC LIMIT ?';
    const rs: relationalStore.ResultSet = await store.querySql(sql, [pattern, limit]);
    return TrackRepository.readArtists(rs);
  }

  private static readAlbums(rs: relationalStore.ResultSet): AlbumInfo[] {
    const result: AlbumInfo[] = [];
    try {
      while (rs.goToNextRow()) {
        const album = new AlbumInfo();
        album.name = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('album')));
        album.artist = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('album_artist')));
        album.trackCount = readNumber(rs, rs.getColumnIndex('cnt'));
        album.coverPath = readText(rs, rs.getColumnIndex('cover'));
        album.duration = readNumber(rs, rs.getColumnIndex('total'));
        result.push(album);
      }
    } finally {
      rs.close();
    }
    return result;
  }

  static async albums(): Promise<AlbumInfo[]> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const sql: string = 'SELECT album, MAX(album_artist) AS album_artist, COUNT(*) AS cnt, ' +
      "MAX(CASE WHEN cover_path <> '' THEN cover_path ELSE '' END) AS cover, SUM(duration) AS total " +
      "FROM tracks WHERE missing = 0 AND album <> '' GROUP BY album ORDER BY album COLLATE NOCASE ASC";
    const rs: relationalStore.ResultSet = await store.querySql(sql);
    return TrackRepository.readAlbums(rs);
  }

  static async albumTracks(albumName: string): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 AND album = ? ` +
      'ORDER BY track_no ASC, title COLLATE NOCASE ASC';
    return TrackRepository.queryTracks(sql, [albumName]);
  }

  private static readArtists(rs: relationalStore.ResultSet): ArtistInfo[] {
    const result: ArtistInfo[] = [];
    try {
      while (rs.goToNextRow()) {
        const artist = new ArtistInfo();
        artist.name = Format.normalizeMetaText(readText(rs, rs.getColumnIndex('artist')));
        artist.trackCount = readNumber(rs, rs.getColumnIndex('cnt'));
        artist.coverPath = readText(rs, rs.getColumnIndex('cover'));
        result.push(artist);
      }
    } finally {
      rs.close();
    }
    return result;
  }

  static async artists(): Promise<ArtistInfo[]> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const sql: string = 'SELECT artist, COUNT(*) AS cnt, ' +
      "MAX(CASE WHEN cover_path <> '' THEN cover_path ELSE '' END) AS cover " +
      "FROM tracks WHERE missing = 0 AND artist <> '' GROUP BY artist ORDER BY artist COLLATE NOCASE ASC";
    const rs: relationalStore.ResultSet = await store.querySql(sql);
    return TrackRepository.readArtists(rs);
  }

  static async artistTracks(artistName: string): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 AND artist = ? ` +
      'ORDER BY album COLLATE NOCASE ASC, track_no ASC';
    return TrackRepository.queryTracks(sql, [artistName]);
  }
}
