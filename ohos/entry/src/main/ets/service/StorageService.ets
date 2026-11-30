import { fileIo as fs, statfs, storageStatistics } from '@kit.CoreFileKit';
import { AppContext } from '../common/AppContext';
import { Logger } from '../common/Logger';
import { TrackRepository } from '../db/TrackRepository';
import { MusicDatabase } from '../db/MusicDatabase';
import { relationalStore } from '@kit.ArkData';

const TAG = 'StorageService';

/** 本地曲库与沙箱占用摘要。空间字节为 -1 表示未能读取。 */
export class LibraryStorageStats {
  audioBytes: number = 0;
  coverBytes: number = 0;
  /** 歌词正文存在 SQLite lyrics 表，非独立 .lrc 文件。 */
  lyricBytes: number = 0;
  lyricCount: number = 0;
  trackCount: number = 0;
  localFileCount: number = 0;
  pendingAudio: number = 0;
  pendingCover: number = 0;
  missingCount: number = 0;
  /** 设备存储剩余；未知为 -1。 */
  freeBytes: number = -1;
  /** 设备存储总量；未知为 -1。 */
  totalBytes: number = -1;
}

/**
 * 离线存储：占用统计、清理失效条目与孤儿文件、剩余空间。
 *
 * 落盘目录：
 * - 手动导入音频：`filesDir/music/`
 * - 局域网同步音频/封面：`filesDir/lan-sync-client/files/`（*.audio / *.jpg）
 * - 导入/内嵌抽取封面：`filesDir/covers/`
 */
export class StorageService {
  /** 局域网同步下载根目录（与 cpp lansync filesRoot 一致）。 */
  static syncFilesDir(): string {
    return `${AppContext.get().filesDir}/lan-sync-client/files`;
  }

  static async stats(): Promise<LibraryStorageStats> {
    const out = new LibraryStorageStats();
    await MusicDatabase.ready(AppContext.get());
    const filesDir: string = AppContext.get().filesDir;
    const musicDir: string = `${filesDir}/music`;
    const coverDir: string = `${filesDir}/covers`;
    const syncDir: string = StorageService.syncFilesDir();

    // 曲库占用与设备空间分开：设备空间失败/不可用不影响前面几项展示。
    try {
      // 同步下载不在 music/，必须把 lan-sync-client/files 算进去，否则「音频占用」几乎为 0。
      out.audioBytes = await StorageService.dirSize(musicDir) +
        await StorageService.dirSize(syncDir, '.audio');
      out.coverBytes = await StorageService.dirSize(coverDir) +
        await StorageService.dirSize(syncDir, '.jpg');
      out.pendingAudio = await TrackRepository.countPendingFileDownloads();
      out.pendingCover = await TrackRepository.countPendingCoverDownloads();

      const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();
      const rs: relationalStore.ResultSet = await store.querySql(
        'SELECT COUNT(*) AS total, ' +
          "SUM(CASE WHEN missing = 0 THEN 1 ELSE 0 END) AS ok, " +
          "SUM(CASE WHEN missing = 1 THEN 1 ELSE 0 END) AS miss, " +
          "SUM(CASE WHEN missing = 0 AND file_path <> '' THEN 1 ELSE 0 END) AS local_files " +
          'FROM tracks',
        []);
      try {
        if (rs.goToNextRow()) {
          out.trackCount = StorageService.readLong(rs, 'ok');
          out.missingCount = StorageService.readLong(rs, 'miss');
          out.localFileCount = StorageService.readLong(rs, 'local_files');
        }
      } finally {
        rs.close();
      }

      // 在线/导入歌词写入 DB，不落独立文件；用 content 字节近似占用。
      const lyricRs: relationalStore.ResultSet = await store.querySql(
        "SELECT COUNT(*) AS cnt, SUM(length(content)) AS bytes FROM lyrics " +
          "WHERE source <> 'none' AND length(trim(content)) > 0",
        []);
      try {
        if (lyricRs.goToNextRow()) {
          out.lyricCount = StorageService.readLong(lyricRs, 'cnt');
          out.lyricBytes = StorageService.readLong(lyricRs, 'bytes');
        }
      } finally {
        lyricRs.close();
      }
    } catch (error) {
      Logger.warn(TAG, `library stats failed: ${JSON.stringify(error)}`);
    }

    StorageService.fillDeviceSpace(out, filesDir);
    return out;
  }

  /**
   * 读取设备存储总量/剩余。
   * 优先 statfs（三方应用可用）；storageStatistics 部分机型对三方会失败或挂起，仅作同步兜底。
   */
  private static fillDeviceSpace(out: LibraryStorageStats, filesDir: string): void {
    out.totalBytes = -1;
    out.freeBytes = -1;

    try {
      out.totalBytes = StorageService.toByteCount(statfs.getTotalSizeSync(filesDir));
      out.freeBytes = StorageService.toByteCount(statfs.getFreeSizeSync(filesDir));
      if (out.totalBytes >= 0 && out.freeBytes >= 0) {
        return;
      }
    } catch (error) {
      Logger.warn(TAG, `statfs sync space failed: ${JSON.stringify(error)}`);
    }

    try {
      out.totalBytes = StorageService.toByteCount(storageStatistics.getTotalSizeSync());
      out.freeBytes = StorageService.toByteCount(storageStatistics.getFreeSizeSync());
    } catch (error) {
      Logger.warn(TAG, `storageStatistics sync space failed: ${JSON.stringify(error)}`);
    }
  }

  /** 统一成 number；非法值返回 -1。 */
  private static toByteCount(value: number): number {
    const n: number = Number(value);
    if (!Number.isFinite(n) || n < 0) {
      return -1;
    }
    return n;
  }

  /**
   * 清理：删除 missing 曲目的库记录与歌单引用；扫描 music/covers 删除未被引用的孤儿文件。
   * 返回清理的曲目条数与文件数。
   */
  static async cleanup(): Promise<CleanupResult> {
    const result = new CleanupResult();
    const store: relationalStore.RdbStore = MusicDatabase.storeOrThrow();

    const missingRs: relationalStore.ResultSet = await store.querySql(
      "SELECT id, file_path, cover_path FROM tracks WHERE missing = 1", []);
    const missingIds: string[] = [];
    try {
      while (missingRs.goToNextRow()) {
        const id: string = missingRs.getString(missingRs.getColumnIndex('id'));
        const filePath: string = missingRs.isColumnNull(missingRs.getColumnIndex('file_path')) ?
          '' : missingRs.getString(missingRs.getColumnIndex('file_path'));
        const coverPath: string = missingRs.isColumnNull(missingRs.getColumnIndex('cover_path')) ?
          '' : missingRs.getString(missingRs.getColumnIndex('cover_path'));
        missingIds.push(id);
        if (StorageService.tryUnlink(filePath)) {
          result.filesRemoved++;
        }
        if (StorageService.tryUnlink(coverPath)) {
          result.filesRemoved++;
        }
      }
    } finally {
      missingRs.close();
    }

    for (const id of missingIds) {
      await store.executeSql('DELETE FROM playlist_tracks WHERE track_id = ?', [id]);
      await store.executeSql('DELETE FROM lyrics WHERE track_id = ?', [id]);
      await store.executeSql('DELETE FROM play_history WHERE track_id = ?', [id]);
      await store.executeSql('DELETE FROM tracks WHERE id = ?', [id]);
      result.tracksRemoved++;
    }

    const keepAudio: Set<string> = new Set<string>();
    const keepCover: Set<string> = new Set<string>();
    const pathRs: relationalStore.ResultSet = await store.querySql(
      "SELECT file_path, cover_path FROM tracks WHERE file_path <> '' OR cover_path <> ''", []);
    try {
      while (pathRs.goToNextRow()) {
        const fp: string = pathRs.isColumnNull(pathRs.getColumnIndex('file_path')) ?
          '' : pathRs.getString(pathRs.getColumnIndex('file_path'));
        const cp: string = pathRs.isColumnNull(pathRs.getColumnIndex('cover_path')) ?
          '' : pathRs.getString(pathRs.getColumnIndex('cover_path'));
        if (fp.length > 0) {
          keepAudio.add(fp);
        }
        if (cp.length > 0) {
          keepCover.add(cp);
        }
      }
    } finally {
      pathRs.close();
    }

    const filesDir: string = AppContext.get().filesDir;
    const syncDir: string = StorageService.syncFilesDir();
    const keepSync: Set<string> = new Set<string>();
    keepAudio.forEach((p: string) => keepSync.add(p));
    keepCover.forEach((p: string) => keepSync.add(p));
    result.filesRemoved += await StorageService.purgeOrphans(`${filesDir}/music`, keepAudio);
    result.filesRemoved += await StorageService.purgeOrphans(`${filesDir}/covers`, keepCover);
    // 同步落盘目录：跳过未完成的 .part，其余未引用文件可删。
    result.filesRemoved += await StorageService.purgeOrphans(syncDir, keepSync, '.part');
    return result;
  }

  private static readLong(rs: relationalStore.ResultSet, column: string): number {
    const index: number = rs.getColumnIndex(column);
    if (index < 0 || rs.isColumnNull(index)) {
      return 0;
    }
    return rs.getLong(index);
  }

  /**
   * 统计目录内文件大小。suffix 非空时仅累计该后缀（小写比较，如 `.audio`）。
   */
  private static async dirSize(dir: string, suffix: string = ''): Promise<number> {
    try {
      if (!fs.accessSync(dir)) {
        return 0;
      }
    } catch (_e) {
      return 0;
    }
    const want: string = suffix.toLowerCase();
    let total: number = 0;
    try {
      const names: string[] = fs.listFileSync(dir);
      for (const name of names) {
        if (want.length > 0 && !name.toLowerCase().endsWith(want)) {
          continue;
        }
        // 未完成下载不计入正式占用。
        if (name.toLowerCase().endsWith('.part')) {
          continue;
        }
        const path: string = `${dir}/${name}`;
        try {
          const st = fs.statSync(path);
          if (st.isFile()) {
            total += st.size;
          }
        } catch (_statErr) {
          // ignore
        }
      }
    } catch (error) {
      Logger.warn(TAG, `dirSize ${dir} failed: ${JSON.stringify(error)}`);
    }
    return total;
  }

  /**
   * 删除目录中未被 keep 引用的文件。skipSuffix 的文件跳过（如 `.part`）。
   */
  private static async purgeOrphans(dir: string, keep: Set<string>,
    skipSuffix: string = ''): Promise<number> {
    let removed: number = 0;
    try {
      if (!fs.accessSync(dir)) {
        return 0;
      }
    } catch (_e) {
      return 0;
    }
    const skip: string = skipSuffix.toLowerCase();
    try {
      const names: string[] = fs.listFileSync(dir);
      for (const name of names) {
        if (skip.length > 0 && name.toLowerCase().endsWith(skip)) {
          continue;
        }
        const path: string = `${dir}/${name}`;
        if (keep.has(path)) {
          continue;
        }
        if (StorageService.tryUnlink(path)) {
          removed++;
        }
      }
    } catch (error) {
      Logger.warn(TAG, `purgeOrphans ${dir} failed: ${JSON.stringify(error)}`);
    }
    return removed;
  }

  private static tryUnlink(path: string): boolean {
    if (path.length === 0) {
      return false;
    }
    try {
      fs.unlinkSync(path);
      return true;
    } catch (_e) {
      return false;
    }
  }
}

export class CleanupResult {
  tracksRemoved: number = 0;
  filesRemoved: number = 0;
}
