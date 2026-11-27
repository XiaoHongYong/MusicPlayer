import { relationalStore } from '@kit.ArkData';
import { Format } from '../common/Format';
import { Track, AlbumInfo, ArtistInfo, TrackSort } from '../model/Track';
import { MusicDatabase } from './MusicDatabase';

const TRACK_COLUMNS: string = 'id, title, artist, album, album_artist, duration, file_path, ' +
  'source_uri, file_size, cover_path, favorite, rating, play_count, last_played, added_at, ' +
  'track_no, missing';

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

  static async recentlyPlayed(limit: number): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 AND last_played > 0 ` +
      'ORDER BY last_played DESC LIMIT ?';
    return TrackRepository.queryTracks(sql, [limit]);
  }

  static async recentlyAdded(limit: number): Promise<Track[]> {
    const sql: string = `SELECT ${TRACK_COLUMNS} FROM tracks WHERE missing = 0 ORDER BY added_at DESC LIMIT ?`;
    return TrackRepository.queryTracks(sql, [limit]);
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

  static async setFavorite(id: string, favorite: boolean): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = { 'favorite': favorite ? 1 : 0 };
    const predicates = new relationalStore.RdbPredicates('tracks');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
  }

  static async setRating(id: string, rating: number): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = { 'rating': rating };
    const predicates = new relationalStore.RdbPredicates('tracks');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
  }

  static async recordPlay(id: string, playedAt: number): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    await store.executeSql(
      'UPDATE tracks SET play_count = play_count + 1, last_played = ? WHERE id = ?', [playedAt, id]);
    await store.executeSql(
      'INSERT INTO play_history (track_id, played_at, duration_played) VALUES (?, ?, 0)', [id, playedAt]);
  }

  static async setMissing(id: string): Promise<void> {
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
    const values: relationalStore.ValuesBucket = { 'missing': 1 };
    const predicates = new relationalStore.RdbPredicates('tracks');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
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
