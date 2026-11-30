import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Format } from '../common/Format';
import { Logger } from '../common/Logger';

const TAG = 'MusicDatabase';

const CREATE_TRACKS = `
CREATE TABLE IF NOT EXISTS tracks (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL DEFAULT '',
  artist TEXT NOT NULL DEFAULT '',
  album TEXT NOT NULL DEFAULT '',
  album_artist TEXT NOT NULL DEFAULT '',
  duration INTEGER NOT NULL DEFAULT 0,
  file_path TEXT NOT NULL DEFAULT '',
  source_uri TEXT NOT NULL DEFAULT '',
  sync_file_id TEXT NOT NULL DEFAULT '',
  sync_cover_file_id TEXT NOT NULL DEFAULT '',
  file_size INTEGER NOT NULL DEFAULT 0,
  cover_path TEXT NOT NULL DEFAULT '',
  favorite INTEGER NOT NULL DEFAULT 0,
  rating INTEGER NOT NULL DEFAULT 0,
  play_count INTEGER NOT NULL DEFAULT 0,
  last_played INTEGER NOT NULL DEFAULT 0,
  added_at INTEGER NOT NULL DEFAULT 0,
  track_no INTEGER NOT NULL DEFAULT 0,
  missing INTEGER NOT NULL DEFAULT 0
)`;

const CREATE_TRACK_INDICES = [
  'CREATE INDEX IF NOT EXISTS idx_tracks_title ON tracks(title)',
  'CREATE INDEX IF NOT EXISTS idx_tracks_artist ON tracks(artist)',
  'CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album)',
  'CREATE INDEX IF NOT EXISTS idx_tracks_favorite ON tracks(favorite)',
  'CREATE INDEX IF NOT EXISTS idx_tracks_last_played ON tracks(last_played)',
  'CREATE INDEX IF NOT EXISTS idx_tracks_added_at ON tracks(added_at)'
];

const CREATE_PLAYLISTS = `
CREATE TABLE IF NOT EXISTS playlists (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  created_at INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL DEFAULT 0
)`;

const CREATE_PLAYLIST_TRACKS = `
CREATE TABLE IF NOT EXISTS playlist_tracks (
  playlist_id TEXT NOT NULL,
  track_id TEXT NOT NULL,
  sort_order INTEGER NOT NULL DEFAULT 0,
  added_at INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (playlist_id, track_id)
)`;

const CREATE_HISTORY = `
CREATE TABLE IF NOT EXISTS play_history (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  track_id TEXT NOT NULL,
  played_at INTEGER NOT NULL DEFAULT 0,
  duration_played INTEGER NOT NULL DEFAULT 0
)`;

const CREATE_LYRICS = `
CREATE TABLE IF NOT EXISTS lyrics (
  track_id TEXT PRIMARY KEY,
  content TEXT NOT NULL DEFAULT '',
  offset_ms INTEGER NOT NULL DEFAULT 0,
  source TEXT NOT NULL DEFAULT 'local',
  updated_at INTEGER NOT NULL DEFAULT 0
)`;

const CREATE_LYRIC_SEARCH_CACHE = `
CREATE TABLE IF NOT EXISTS lyric_search_cache (
  cache_key TEXT PRIMARY KEY,
  artist TEXT NOT NULL DEFAULT '',
  title TEXT NOT NULL DEFAULT '',
  result_json TEXT NOT NULL DEFAULT '[]',
  searched_at INTEGER NOT NULL DEFAULT 0
)`;

const CREATE_ALBUM_ART_SEARCH_HISTORY = `
CREATE TABLE IF NOT EXISTS album_art_search_history (
  cache_key TEXT PRIMARY KEY,
  searched_at INTEGER NOT NULL DEFAULT 0
)`;

const CREATE_APP_STATE = `
CREATE TABLE IF NOT EXISTS app_state (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL DEFAULT ''
)`;

const CREATE_SYNC_OUTBOX = `
CREATE TABLE IF NOT EXISTS sync_outbox (
  operation_id TEXT PRIMARY KEY,
  collection TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  op TEXT NOT NULL DEFAULT 'upsert',
  payload_json TEXT NOT NULL DEFAULT '',
  node_time INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL DEFAULT 0
)`;

/**
 * RelationalStore 的初始化入口。所有仓储方法都在使用前调用 ready()。
 */
export class MusicDatabase {
  private static store: relationalStore.RdbStore | null = null;
  private static initPromise: Promise<void> | null = null;

  static ready(context: common.UIAbilityContext): Promise<void> {
    if (MusicDatabase.initPromise === null) {
      MusicDatabase.initPromise = MusicDatabase.doInit(context);
    }
    return MusicDatabase.initPromise;
  }

  private static async doInit(context: common.UIAbilityContext): Promise<void> {
    const config: relationalStore.StoreConfig = {
      name: 'music_library.db',
      securityLevel: relationalStore.SecurityLevel.S1
    };
    const store = await relationalStore.getRdbStore(context, config);
    await store.executeSql(CREATE_TRACKS);
    for (const sql of CREATE_TRACK_INDICES) {
      await store.executeSql(sql);
    }
    await store.executeSql(CREATE_PLAYLISTS);
    await store.executeSql(CREATE_PLAYLIST_TRACKS);
    await store.executeSql(CREATE_HISTORY);
    await store.executeSql(CREATE_LYRICS);
    await store.executeSql(CREATE_LYRIC_SEARCH_CACHE);
    await store.executeSql(CREATE_ALBUM_ART_SEARCH_HISTORY);
    await store.executeSql(CREATE_APP_STATE);
    await store.executeSql(CREATE_SYNC_OUTBOX);
    MusicDatabase.store = store;
    await MusicDatabase.migrateSyncFileId(store);
    await MusicDatabase.migrateSyncCoverFileId(store);
    await MusicDatabase.migrateEncodedMetadata(store);
    Logger.info(TAG, 'Database initialized');
  }

  /** 为文件同步增加 sync_file_id 列（已存在则忽略错误）。 */
  private static async migrateSyncFileId(store: relationalStore.RdbStore): Promise<void> {
    const flagKey: string = 'schema_sync_file_id_v1';
    const flagRs: relationalStore.ResultSet = await store.querySql(
      'SELECT value FROM app_state WHERE key = ? LIMIT 1', [flagKey]);
    let done: boolean = false;
    try {
      if (flagRs.goToNextRow()) {
        const index: number = flagRs.getColumnIndex('value');
        done = !flagRs.isColumnNull(index) && flagRs.getString(index) === '1';
      }
    } finally {
      flagRs.close();
    }
    if (done) {
      return;
    }
    try {
      await store.executeSql(
        "ALTER TABLE tracks ADD COLUMN sync_file_id TEXT NOT NULL DEFAULT ''");
    } catch (_e) {
      // 列已存在时忽略
    }
    await store.executeSql(
      'INSERT OR REPLACE INTO app_state (key, value) VALUES (?, ?)', [flagKey, '1']);
  }

  /** 为目录级封面同步增加 sync_cover_file_id 列（已存在则忽略错误）。 */
  private static async migrateSyncCoverFileId(store: relationalStore.RdbStore): Promise<void> {
    const flagKey: string = 'schema_sync_cover_file_id_v1';
    const flagRs: relationalStore.ResultSet = await store.querySql(
      'SELECT value FROM app_state WHERE key = ? LIMIT 1', [flagKey]);
    let done: boolean = false;
    try {
      if (flagRs.goToNextRow()) {
        const index: number = flagRs.getColumnIndex('value');
        done = !flagRs.isColumnNull(index) && flagRs.getString(index) === '1';
      }
    } finally {
      flagRs.close();
    }
    if (done) {
      return;
    }
    try {
      await store.executeSql(
        "ALTER TABLE tracks ADD COLUMN sync_cover_file_id TEXT NOT NULL DEFAULT ''");
    } catch (_e) {
      // 列已存在时忽略
    }
    await store.executeSql(
      'INSERT OR REPLACE INTO app_state (key, value) VALUES (?, ?)', [flagKey, '1']);
  }

  /**
   * 将已入库的 URL 编码标题/艺术家/专辑解码为明文，保证搜索和按艺术家/专辑查询可用。
   */
  private static async migrateEncodedMetadata(store: relationalStore.RdbStore): Promise<void> {
    const flagKey: string = 'meta_uri_decoded_v2';
    const flagRs: relationalStore.ResultSet = await store.querySql(
      'SELECT value FROM app_state WHERE key = ? LIMIT 1', [flagKey]);
    let done: boolean = false;
    try {
      if (flagRs.goToNextRow()) {
        const index: number = flagRs.getColumnIndex('value');
        done = !flagRs.isColumnNull(index) && flagRs.getString(index) === '1';
      }
    } finally {
      flagRs.close();
    }
    if (done) {
      return;
    }

    const rs: relationalStore.ResultSet = await store.querySql(
      'SELECT id, title, artist, album, album_artist FROM tracks WHERE ' +
        "instr(title, '%') > 0 OR instr(artist, '%') > 0 OR " +
        "instr(album, '%') > 0 OR instr(album_artist, '%') > 0", []);
    let fixed: number = 0;
    try {
      while (rs.goToNextRow()) {
        const id: string = rs.getString(rs.getColumnIndex('id'));
        const titleRaw: string = rs.isColumnNull(rs.getColumnIndex('title')) ?
          '' : rs.getString(rs.getColumnIndex('title'));
        const artistRaw: string = rs.isColumnNull(rs.getColumnIndex('artist')) ?
          '' : rs.getString(rs.getColumnIndex('artist'));
        const albumRaw: string = rs.isColumnNull(rs.getColumnIndex('album')) ?
          '' : rs.getString(rs.getColumnIndex('album'));
        const albumArtistRaw: string = rs.isColumnNull(rs.getColumnIndex('album_artist')) ?
          '' : rs.getString(rs.getColumnIndex('album_artist'));
        const title: string = Format.normalizeMetaText(titleRaw);
        const artist: string = Format.normalizeMetaText(artistRaw);
        const album: string = Format.normalizeMetaText(albumRaw);
        const albumArtist: string = Format.normalizeMetaText(albumArtistRaw);
        if (title === titleRaw && artist === artistRaw && album === albumRaw &&
          albumArtist === albumArtistRaw) {
          continue;
        }
        await store.executeSql(
          'UPDATE tracks SET title = ?, artist = ?, album = ?, album_artist = ? WHERE id = ?',
          [title, artist, album, albumArtist, id]);
        fixed++;
      }
    } finally {
      rs.close();
    }

    await store.executeSql(
      'INSERT OR REPLACE INTO app_state (key, value) VALUES (?, ?)', [flagKey, '1']);
    if (fixed > 0) {
      Logger.info(TAG, `Normalized URI metadata for ${fixed} tracks`);
    }
  }

  static storeOrThrow(): relationalStore.RdbStore {
    if (MusicDatabase.store === null) {
      throw new Error('MusicDatabase is not ready');
    }
    return MusicDatabase.store;
  }
}
