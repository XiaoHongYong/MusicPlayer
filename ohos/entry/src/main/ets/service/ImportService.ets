import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { AppContext } from '../common/AppContext';
import { Format } from '../common/Format';
import { Logger } from '../common/Logger';
import { Track } from '../model/Track';
import { TrackRepository } from '../db/TrackRepository';
import { CoverService } from './CoverService';

const TAG = 'ImportService';

export type ImportProgress = (done: number, total: number, currentName: string) => void;

export class ImportResult {
  imported: number = 0;
  duplicated: number = 0;
  failed: number = 0;
}

/**
 * 选择本地音频文件，复制到应用沙箱，读取标签和封面后写入曲库。
 */
export class ImportService {
  static musicDir(): string {
    const dir: string = `${AppContext.get().filesDir}/music`;
    ImportService.ensureDir(dir);
    return dir;
  }

  static coverDir(): string {
    const dir: string = `${AppContext.get().filesDir}/covers`;
    ImportService.ensureDir(dir);
    return dir;
  }

  private static ensureDir(dir: string): void {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  }

  static async importFromPicker(onProgress: ImportProgress | null = null): Promise<ImportResult> {
    const result = new ImportResult();
    try {
      const audioPicker = new picker.AudioViewPicker(AppContext.get());
      const options = new picker.AudioSelectOptions();
      options.maxSelectNumber = 200;
      const uris: string[] = await audioPicker.select(options);
      for (let i = 0; i < uris.length; i++) {
        if (onProgress !== null) {
          onProgress(i, uris.length, Format.fileName(uris[i]));
        }
        const outcome: number = await ImportService.importUri(uris[i]);
        if (outcome === 1) {
          result.imported++;
        } else if (outcome === 0) {
          result.duplicated++;
        } else {
          result.failed++;
        }
      }
      if (onProgress !== null) {
        onProgress(uris.length, uris.length, '');
      }
    } catch (error) {
      Logger.error(TAG, `pick audio failed: ${JSON.stringify(error)}`);
      result.failed++;
    }
    return result;
  }

  /**
   * 返回 1 表示导入成功，0 表示重复，-1 表示失败。
   */
  static async importUri(uri: string): Promise<number> {
    let copiedPath: string = '';
    try {
      const id: string = `${Date.now()}_${Math.floor(Math.random() * 100000)}`;
      const fileName: string = Format.fileName(uri.split('?')[0]);
      const ext: string = Format.fileExtension(fileName);
      const baseName: string = ImportService.sanitize(ImportService.titleFromFile(fileName));
      const suffix: string = ext.length > 0 ? `.${ext}` : '.mp3';
      copiedPath = `${ImportService.musicDir()}/${id}_${baseName}${suffix}`;

      const sourceFile: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      try {
        fs.copyFileSync(sourceFile.fd, copiedPath);
      } finally {
        fs.closeSync(sourceFile);
      }

      const stat: fs.Stat = fs.statSync(copiedPath);
      const metadata = await ImportService.readMetadata(copiedPath);
      const title: string = metadata.title.length > 0 ? metadata.title : ImportService.titleFromFile(baseName);
      const artist: string = metadata.artist;
      const album: string = metadata.album;

      const duplicate: Track | null = await TrackRepository.findDuplicate(uri, stat.size, title, artist);
      if (duplicate !== null) {
        if (metadata.cover !== null) {
          await metadata.cover.release();
        }
        ImportService.deleteQuietly(copiedPath);
        return 0;
      }

      const coverPath: string = `${ImportService.coverDir()}/${id}.jpg`;
      const savedCover: boolean = await ImportService.saveArtwork(metadata.cover, coverPath);

      const track = new Track();
      track.id = id;
      track.title = title;
      track.artist = artist;
      track.album = album;
      track.albumArtist = metadata.albumArtist;
      track.duration = metadata.duration;
      track.filePath = copiedPath;
      track.sourceUri = uri;
      track.fileSize = stat.size;
      track.coverPath = savedCover ? coverPath : '';
      track.addedAt = Date.now();
      track.trackNo = metadata.trackNo;
      if (metadata.cover !== null) {
        await metadata.cover.release();
      }
      await TrackRepository.insert(track);
      return 1;
    } catch (error) {
      Logger.error(TAG, `import failed: ${JSON.stringify(error)}`);
      if (copiedPath.length > 0) {
        ImportService.deleteQuietly(copiedPath);
      }
      return -1;
    }
  }

  private static sanitize(name: string): string {
    const cleaned: string = name.replace(/[\\/:*?"<>|]/g, '_').trim();
    const limited: string = cleaned.length > 80 ? cleaned.substring(0, 80) : cleaned;
    return limited.length > 0 ? limited : 'audio';
  }

  private static titleFromFile(name: string): string {
    const dot: number = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  private static deleteQuietly(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (error) {
      Logger.warn(TAG, 'delete temp file failed');
    }
  }

  private static async readMetadata(filePath: string): Promise<TrackMetadata> {
    const result = new TrackMetadata();
    const file: fs.File = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    const stat: fs.Stat = fs.statSync(file.fd);
    const extractor = await media.createAVMetadataExtractor();
    try {
      extractor.fdSrc = { fd: file.fd, offset: 0, length: stat.size };
      const metadata = await extractor.fetchMetadata();
      result.title = metadata.title === undefined ? '' : metadata.title.trim();
      result.artist = metadata.artist === undefined ? '' : metadata.artist.trim();
      result.album = metadata.album === undefined ? '' : metadata.album.trim();
      result.albumArtist = metadata.albumArtist === undefined ? '' : metadata.albumArtist.trim();
      const durationText: string = metadata.duration === undefined ? '0' : metadata.duration;
      const duration: number = parseInt(durationText, 10);
      result.duration = Number.isNaN(duration) ? 0 : duration;
      try {
        result.cover = await extractor.fetchAlbumCover();
      } catch (coverError) {
        result.cover = null;
      }
    } finally {
      await extractor.release();
      fs.closeSync(file);
    }
    return result;
  }

  private static async saveArtwork(cover: image.PixelMap | null, destination: string): Promise<boolean> {
    if (cover === null) {
      return false;
    }
    return CoverService.saveCover(cover, destination);
  }
}

class TrackMetadata {
  title: string = '';
  artist: string = '';
  album: string = '';
  albumArtist: string = '';
  duration: number = 0;
  trackNo: number = 0;
  cover: image.PixelMap | null = null;
}
