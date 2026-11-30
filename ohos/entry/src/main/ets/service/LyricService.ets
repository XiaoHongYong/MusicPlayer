import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { AppContext } from '../common/AppContext';
import { Logger } from '../common/Logger';
import { LyricDocument, LyricLine, LyricRecord } from '../model/Lyric';
import { LyricRepository } from '../db/LyricRepository';
import { LrcParser } from './LrcParser';

const TAG = 'LyricService';

export class LyricService {
  private static cache: Map<string, LyricDocument> = new Map<string, LyricDocument>();

  static async load(trackId: string): Promise<LyricDocument> {
    const cached: LyricDocument | undefined = LyricService.cache.get(trackId);
    if (cached !== undefined) {
      return cached;
    }
    const record: LyricRecord | null = await LyricRepository.get(trackId);
    let document: LyricDocument;
    if (record === null || record.content.length === 0) {
      document = new LyricDocument();
    } else {
      document = LrcParser.parse(record.content);
      document.offsetMs = record.offsetMs;
    }
    if (LyricService.cache.size >= 30) {
      LyricService.cache.clear();
    }
    LyricService.cache.set(trackId, document);
    return document;
  }

  static async raw(trackId: string): Promise<string> {
    const record: LyricRecord | null = await LyricRepository.get(trackId);
    return record === null ? '' : record.content;
  }

  static async importLrc(trackId: string): Promise<boolean> {
    try {
      const documentPicker = new picker.DocumentViewPicker(AppContext.get());
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['歌词|.lrc', '文本|.txt'];
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return false;
      }
      const content: string = LyricService.readTextFile(uris[0]);
      if (content.trim().length === 0) {
        return false;
      }
      await LyricRepository.save(trackId, content, 'import');
      LyricService.cache.delete(trackId);
      // 保留用户已经设置的偏移量。
      const record: LyricRecord | null = await LyricRepository.get(trackId);
      const document: LyricDocument = LrcParser.parse(content);
      if (record !== null) {
        document.offsetMs = record.offsetMs;
      }
      LyricService.cache.set(trackId, document);
      return true;
    } catch (error) {
      Logger.error(TAG, `import lrc failed: ${JSON.stringify(error)}`);
      return false;
    }
  }

  static async setOffset(trackId: string, offsetMs: number): Promise<void> {
    await LyricRepository.setOffset(trackId, offsetMs);
    const cached: LyricDocument | undefined = LyricService.cache.get(trackId);
    if (cached !== undefined) {
      cached.offsetMs = offsetMs;
    }
  }

  static applyOffset(document: LyricDocument, positionMs: number): number {
    return positionMs - document.offsetMs;
  }

  static currentIndex(document: LyricDocument, positionMs: number): number {
    return LrcParser.indexAt(document, positionMs);
  }

  static currentText(document: LyricDocument, positionMs: number): string {
    const index: number = LrcParser.indexAt(document, positionMs);
    if (index < 0 || index >= document.lines.length) {
      return '';
    }
    const line: LyricLine = document.lines[index];
    return line.text;
  }

  static clearCache(trackId: string): void {
    LyricService.cache.delete(trackId);
  }

  /** 标记无歌词（含歌词错误时清除），并清空内存缓存。 */
  static async markAsNone(trackId: string): Promise<void> {
    await LyricRepository.markNone(trackId);
    LyricService.cache.delete(trackId);
  }

  static async isMarkedNone(trackId: string): Promise<boolean> {
    return LyricRepository.isMarkedNone(trackId);
  }

  private static readTextFile(uri: string): string {
    const file: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const stat: fs.Stat = fs.statSync(file.fd);
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fs.readSync(file.fd, buffer);
      return LyricService.decode(buffer);
    } finally {
      fs.closeSync(file);
    }
  }

  private static decode(buffer: ArrayBuffer): string {
    const raw: Uint8Array = new Uint8Array(buffer);
    let start: number = 0;
    if (raw.length >= 3 && raw[0] === 0xEF && raw[1] === 0xBB && raw[2] === 0xBF) {
      start = 3;
    }
    const body: Uint8Array = raw.subarray(start);
    const utf8: string = new util.TextDecoder('utf-8').decodeToString(body);
    if (utf8.indexOf('�') < 0) {
      return utf8;
    }
    try {
      return new util.TextDecoder('gb18030').decodeToString(body);
    } catch (error) {
      Logger.warn(TAG, 'gb18030 decode failed, fallback to utf-8');
      return utf8;
    }
  }
}
