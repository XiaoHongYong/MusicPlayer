import { Logger } from '../common/Logger';
import { Track } from '../model/Track';
import { TrackRepository } from '../db/TrackRepository';
import { LibraryEvents } from '../service/LibraryEvents';

const TAG = 'SyncApplyService';

interface TrackPayload {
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
}

interface SyncEntity {
  collection?: string;
  entity_id?: string;
  payload?: TrackPayload;
  updated_at?: number;
}

interface SyncChange {
  operation_id?: string;
  collection?: string;
  entity_id?: string;
  op?: string;
  payload?: TrackPayload;
}

function trackFromPayload(id: string, payload: TrackPayload, updatedAt: number): Track {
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
  track.fileSize = payload.file_size ?? 0;
  track.addedAt = payload.added_at ?? (updatedAt > 0 ? updatedAt : Date.now());
  track.rating = payload.rating ?? 0;
  track.playCount = payload.play_count ?? 0;
  track.missing = payload.deleted === true;
  return track;
}

/**
 * 将局域网同步快照/变更落到本地曲库。
 * 元数据写入 sync_file_id；音频本体由 SyncFileService 按需下载。
 */
export class SyncApplyService {
  static async applySnapshotItems(itemsJson: string): Promise<string> {
    try {
      const items = JSON.parse(itemsJson) as SyncEntity[];
      if (!Array.isArray(items)) {
        return '{"status":"rejected","code":"bad_json","message":"items not array"}';
      }
      let applied = 0;
      let withFileId = 0;
      for (let i = 0; i < items.length; i++) {
        const ent = items[i];
        if (`${ent.collection ?? ''}` !== 'music_tracks') {
          continue;
        }
        const id = `${ent.entity_id ?? ''}`;
        if (id.length === 0) {
          continue;
        }
        const track = trackFromPayload(id, ent.payload ?? {}, ent.updated_at ?? 0);
        if (track.syncFileId.length > 0) {
          withFileId += 1;
        } else {
          Logger.warn(TAG, `snapshot track missing file_id id=${id} title=${track.title}`);
        }
        await TrackRepository.upsertFromSync(track);
        applied += 1;
      }
      if (applied > 0) {
        LibraryEvents.notify();
      }
      Logger.info(TAG, `applySnapshot applied=${applied} withFileId=${withFileId}`);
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
      for (let i = 0; i < changes.length; i++) {
        const ch = changes[i];
        const opId = `${ch.operation_id ?? ''}`;
        const collection = `${ch.collection ?? ''}`;
        const entityId = `${ch.entity_id ?? ''}`;
        const op = `${ch.op ?? ''}`;
        if (collection === 'music_tracks' && entityId.length > 0) {
          if (op === 'delete') {
            await TrackRepository.setMissing(entityId);
          } else if (op === 'upsert') {
            const track = trackFromPayload(entityId, ch.payload ?? {}, 0);
            await TrackRepository.upsertFromSync(track);
          }
        }
        if (opId.length > 0) {
          parts.push(`{"status":"applied","operation_id":"${opId}"}`);
        }
      }
      if (parts.length > 0) {
        LibraryEvents.notify();
      }
      return `{"results":[${parts.join(',')}]}`;
    } catch (e) {
      Logger.error(TAG, `applyChanges failed: ${e}`);
      return '{"results":[]}';
    }
  }
}
