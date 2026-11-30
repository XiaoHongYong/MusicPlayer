import { Logger } from '../common/Logger';
import { Track } from '../model/Track';
import { PlaylistRepository } from '../db/PlaylistRepository';
import { LyricRepository } from '../db/LyricRepository';
import { TrackRepository } from '../db/TrackRepository';
import { LibraryEvents } from '../service/LibraryEvents';
import { LyricEvents } from '../service/LyricEvents';

const TAG = 'SyncApplyService';

/** 同步 payload 字段按 collection 选用；未用字段可缺省。 */
interface SyncPayload {
  title?: string;
  artist?: string;
  album?: string;
  album_artist?: string;
  duration?: number;
  track_no?: number;
  source_path?: string;
  file_size?: number;
  added_at?: number;
  rating?: number;
  play_count?: number;
  deleted?: boolean;
  file_id?: string;
  cover_file_id?: string;
  assigned_id?: string;
  client_id?: string;
  name?: string;
  playlist_id?: string;
  track_id?: string;
  position?: number;
  favorite?: boolean;
  played_at?: number;
  content?: string;
  source?: string;
  offset_ms?: number;
}

interface SyncEntity {
  collection?: string;
  entity_id?: string;
  payload?: SyncPayload;
  updated_at?: number;
}

interface SyncChange {
  operation_id?: string;
  collection?: string;
  entity_id?: string;
  op?: string;
  payload?: SyncPayload;
}

function trackFromPayload(id: string, payload: SyncPayload, updatedAt: number): Track {
  const track = new Track();
  track.id = id;
  track.title = `${payload.title ?? ''}`;
  track.artist = `${payload.artist ?? ''}`;
  track.album = `${payload.album ?? ''}`;
  track.albumArtist = `${payload.album_artist ?? track.artist}`;
  track.duration = payload.duration ?? 0;
  track.trackNo = payload.track_no ?? 0;
  track.sourceUri = `lansync://track/${id}`;
  track.filePath = '';
  track.syncFileId = `${payload.file_id ?? ''}`;
  track.syncCoverFileId = `${payload.cover_file_id ?? ''}`;
  track.fileSize = payload.file_size ?? 0;
  track.addedAt = payload.added_at ?? (updatedAt > 0 ? updatedAt : Date.now());
  track.rating = payload.rating ?? 0;
  track.playCount = payload.play_count ?? 0;
  track.missing = payload.deleted === true;
  return track;
}

function escapeJson(value: string): string {
  return value.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}

/**
 * 将局域网同步快照/变更落到本地曲库。
 * 元数据写入 sync_file_id / sync_cover_file_id；音频与目录封面由 SyncFileService 拉取。
 */
export class SyncApplyService {
  private static async applyTrackEntity(id: string, payload: SyncPayload, updatedAt: number): Promise<boolean> {
    if (id.length === 0) {
      return false;
    }
    const track = trackFromPayload(id, payload, updatedAt);
    await TrackRepository.upsertFromSync(track);
    return true;
  }

  private static async applyPlaylistEntity(id: string, payload: SyncPayload, updatedAt: number): Promise<boolean> {
    if (id.length === 0) {
      return false;
    }
    if (payload.deleted === true) {
      await PlaylistRepository.remove(id, true);
      return true;
    }
    const assigned = `${payload.assigned_id ?? ''}`.trim();
    const clientId = `${payload.client_id ?? id}`.trim();
    // 手机新建歌单经桌面 Merged 后：把本地 playlist_* 融合为桌面十进制 id。
    if (assigned.length > 0 && assigned !== id) {
      const name = `${payload.name ?? ''}`.trim();
      await PlaylistRepository.remapId(clientId.length > 0 ? clientId : id, assigned,
        name.length > 0 ? name : `歌单 ${assigned}`, updatedAt);
      return true;
    }
    const name = `${payload.name ?? ''}`.trim();
    await PlaylistRepository.upsertFromSync(id, name.length > 0 ? name : `歌单 ${id}`, updatedAt);
    return true;
  }

  private static async applyPlaylistTrackEntity(entityId: string, payload: SyncPayload,
    updatedAt: number): Promise<boolean> {
    let playlistId = `${payload.playlist_id ?? ''}`.trim();
    let trackId = `${payload.track_id ?? ''}`.trim();
    if ((playlistId.length === 0 || trackId.length === 0) && entityId.indexOf(':') > 0) {
      const parts = entityId.split(':');
      if (parts.length >= 2) {
        playlistId = playlistId.length > 0 ? playlistId : parts[0];
        trackId = trackId.length > 0 ? trackId : parts.slice(1).join(':');
      }
    }
    if (playlistId.length === 0 || trackId.length === 0) {
      return false;
    }
    if (payload.deleted === true) {
      await PlaylistRepository.removeTrack(playlistId, trackId, true);
      return true;
    }
    const position = payload.position ?? 0;
    await PlaylistRepository.upsertTrackFromSync(playlistId, trackId, position, updatedAt);
    return true;
  }

  private static async applyFavoriteEntity(id: string, payload: SyncPayload): Promise<boolean> {
    if (id.length === 0) {
      return false;
    }
    if (payload.deleted === true) {
      await TrackRepository.setFavorite(id, false, true);
      return true;
    }
    const favorite = payload.favorite !== false;
    await TrackRepository.setFavorite(id, favorite, true);
    return true;
  }

  private static async applyRatingEntity(id: string, payload: SyncPayload): Promise<boolean> {
    if (id.length === 0) {
      return false;
    }
    if (payload.deleted === true) {
      await TrackRepository.setRating(id, 0, true);
      return true;
    }
    let rating = payload.rating ?? 0;
    if (rating < 0) {
      rating = 0;
    }
    if (rating > 5) {
      rating = 5;
    }
    // setRating(fromSync) 内会在 ≥4 星时同步抬收藏。
    await TrackRepository.setRating(id, rating, true);
    return true;
  }

  private static async applyPlayHistoryEntity(entityId: string, payload: SyncPayload): Promise<boolean> {
    let trackId = `${payload.track_id ?? ''}`.trim();
    let playedAt = payload.played_at ?? 0;
    if ((trackId.length === 0 || playedAt <= 0) && entityId.indexOf(':') > 0) {
      const parts = entityId.split(':');
      if (parts.length >= 2) {
        if (trackId.length === 0) {
          trackId = parts[0];
        }
        if (playedAt <= 0) {
          playedAt = Number.parseInt(parts[1], 10);
        }
      }
    }
    if (trackId.length === 0 || !(playedAt > 0)) {
      return false;
    }
    if (payload.deleted === true) {
      return true;
    }
    await TrackRepository.upsertPlayHistoryFromSync(trackId, playedAt);
    return true;
  }

  private static async applyLyricsEntity(entityId: string, payload: SyncPayload): Promise<boolean> {
    let trackId = `${payload.track_id ?? ''}`.trim();
    if (trackId.length === 0) {
      trackId = entityId;
    }
    if (trackId.length === 0) {
      return false;
    }
    if (payload.deleted === true) {
      await LyricRepository.remove(trackId);
      LyricEvents.notify(trackId);
      return true;
    }
    const content = `${payload.content ?? ''}`;
    if (content.trim().length === 0) {
      await LyricRepository.markNone(trackId);
      LyricEvents.notify(trackId);
      return true;
    }
    const existing = await LyricRepository.get(trackId);
    // 用户本地/在线导入的歌词优先，不被同步覆盖。
    if (existing !== null &&
      (existing.source === 'import' || existing.source === 'online' || existing.source === 'local') &&
      existing.content.trim().length > 0) {
      return true;
    }
    await LyricRepository.save(trackId, content, 'sync', true);
    const offset = payload.offset_ms ?? 0;
    if (offset !== 0) {
      await LyricRepository.setOffset(trackId, offset);
    }
    LyricEvents.notify(trackId);
    return true;
  }

  private static async applyEntity(collection: string, entityId: string, payload: SyncPayload,
    updatedAt: number): Promise<boolean> {
    if (collection === 'music_tracks') {
      return SyncApplyService.applyTrackEntity(entityId, payload, updatedAt);
    }
    if (collection === 'music_playlists') {
      return SyncApplyService.applyPlaylistEntity(entityId, payload, updatedAt);
    }
    if (collection === 'music_playlist_tracks') {
      return SyncApplyService.applyPlaylistTrackEntity(entityId, payload, updatedAt);
    }
    if (collection === 'music_favorites') {
      return SyncApplyService.applyFavoriteEntity(entityId, payload);
    }
    if (collection === 'music_ratings') {
      return SyncApplyService.applyRatingEntity(entityId, payload);
    }
    if (collection === 'music_play_history') {
      return SyncApplyService.applyPlayHistoryEntity(entityId, payload);
    }
    if (collection === 'music_lyrics') {
      return SyncApplyService.applyLyricsEntity(entityId, payload);
    }
    return false;
  }

  static async applySnapshotItems(itemsJson: string): Promise<string> {
    try {
      const items = JSON.parse(itemsJson) as SyncEntity[];
      if (!Array.isArray(items)) {
        return '{"status":"rejected","code":"bad_json","message":"items not array"}';
      }
      let applied = 0;
      let withFileId = 0;
      let playlists = 0;
      let memberships = 0;
      let favorites = 0;
      let ratings = 0;
      let history = 0;
      let lyrics = 0;
      for (let i = 0; i < items.length; i++) {
        const ent = items[i];
        const collection = `${ent.collection ?? ''}`;
        const id = `${ent.entity_id ?? ''}`;
        if (id.length === 0) {
          continue;
        }
        const payload: SyncPayload = ent.payload ?? {};
        const ok = await SyncApplyService.applyEntity(collection, id, payload, ent.updated_at ?? 0);
        if (!ok) {
          continue;
        }
        applied += 1;
        if (collection === 'music_tracks') {
          const fileId = `${payload.file_id ?? ''}`;
          if (fileId.length > 0) {
            withFileId += 1;
          } else {
            Logger.warn(TAG, `snapshot track missing file_id id=${id}`);
          }
        } else if (collection === 'music_playlists') {
          playlists += 1;
        } else if (collection === 'music_playlist_tracks') {
          memberships += 1;
        } else if (collection === 'music_favorites') {
          favorites += 1;
        } else if (collection === 'music_ratings') {
          ratings += 1;
        } else if (collection === 'music_play_history') {
          history += 1;
        } else if (collection === 'music_lyrics') {
          lyrics += 1;
        }
      }
      if (applied > 0) {
        LibraryEvents.notify();
      }
      Logger.info(TAG,
        `applySnapshot applied=${applied} tracksFileId=${withFileId} playlists=${playlists} ` +
          `memberships=${memberships} favorites=${favorites} ratings=${ratings} ` +
          `history=${history} lyrics=${lyrics}`);
      return '{"status":"applied"}';
    } catch (e) {
      Logger.error(TAG, `applySnapshot failed: ${e}`);
      return '{"status":"rejected","code":"apply_failed","message":"applySnapshot failed"}';
    }
  }

  static async applyChanges(changesJson: string): Promise<string> {
    try {
      const changes = JSON.parse(changesJson) as SyncChange[];
      if (!Array.isArray(changes)) {
        return '{"results":[]}';
      }
      const parts: string[] = [];
      let touched = false;
      for (let i = 0; i < changes.length; i++) {
        const ch = changes[i];
        const opId = `${ch.operation_id ?? ''}`;
        const collection = `${ch.collection ?? ''}`;
        const entityId = `${ch.entity_id ?? ''}`;
        const op = `${ch.op ?? ''}`;
        if (entityId.length > 0) {
          if (op === 'delete') {
            if (collection === 'music_tracks') {
              await TrackRepository.setMissing(entityId);
              touched = true;
            } else if (collection === 'music_playlists') {
              await PlaylistRepository.remove(entityId, true);
              touched = true;
            } else if (collection === 'music_playlist_tracks') {
              await SyncApplyService.applyPlaylistTrackEntity(entityId, { deleted: true }, 0);
              touched = true;
            } else if (collection === 'music_favorites') {
              await TrackRepository.setFavorite(entityId, false, true);
              touched = true;
            } else if (collection === 'music_ratings') {
              await TrackRepository.setRating(entityId, 0, true);
              touched = true;
            } else if (collection === 'music_lyrics') {
              await LyricRepository.remove(entityId, true);
              LyricEvents.notify(entityId);
              touched = true;
            }
          } else if (op === 'upsert' || op.length === 0) {
            const payload: SyncPayload = ch.payload ?? {};
            const ok = await SyncApplyService.applyEntity(collection, entityId, payload, 0);
            if (ok) {
              touched = true;
            }
          }
        }
        if (opId.length > 0) {
          parts.push(`{"status":"applied","operation_id":"${escapeJson(opId)}"}`);
        }
      }
      if (touched) {
        LibraryEvents.notify();
      }
      return `{"results":[${parts.join(',')}]}`;
    } catch (e) {
      Logger.error(TAG, `applyChanges failed: ${e}`);
      return '{"results":[]}';
    }
  }
}
