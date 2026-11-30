import { util } from '@kit.ArkTS';
import { Logger } from '../common/Logger';
import { MlClient } from '../protocol/MlClient';
import { MlLyricsInfo, MlSearchResult } from '../protocol/MlTypes';
import { LyricDocument } from '../model/Lyric';
import { LyricRepository } from '../db/LyricRepository';
import { LrcParser } from './LrcParser';
import { LyricEvents } from './LyricEvents';
import { LyricService } from './LyricService';
import { PlayerService } from './PlayerService';

const TAG = 'LyricSearchService';
const MATCH_OK: number = 60;

export class LyricContent {
  content: string = '';
  document: LyricDocument = new LyricDocument();

  constructor(content: string, document: LyricDocument) {
    this.content = content;
    this.document = document;
  }
}

/**
 * 在线歌词搜索与下载：封装 MLProtocol，落盘后刷新当前播放会话。
 */
export class LyricSearchService {
  static async search(artist: string, title: string, page: number = 0): Promise<MlSearchResult> {
    const result: MlSearchResult = await MlClient.search(artist.trim(), title.trim(), false, page);
    for (let i = 0; i < result.files.length; i++) {
      result.files[i].matchValue = LyricSearchService.calMatchValue(artist, title, result.files[i]);
    }
    result.files.sort((a: MlLyricsInfo, b: MlLyricsInfo) => {
      if (b.matchValue !== a.matchValue) {
        return b.matchValue - a.matchValue;
      }
      return b.downloads - a.downloads;
    });
    return result;
  }

  /**
   * 只下载并解析，不写入曲库，用于搜索结果预览。
   */
  static async fetchContent(info: MlLyricsInfo): Promise<LyricContent | null> {
    if (info.link.length === 0) {
      return null;
    }
    try {
      const raw: Uint8Array = await MlClient.download(info.link);
      const content: string = LyricSearchService.decodeLyrics(raw);
      if (content.trim().length === 0) {
        return null;
      }
      const document: LyricDocument = LrcParser.parse(content);
      if (document.lines.length === 0) {
        Logger.warn(TAG, 'downloaded lyrics has no lines');
        return null;
      }
      return new LyricContent(content, document);
    } catch (error) {
      Logger.error(TAG, `fetchContent failed: ${JSON.stringify(error)}`);
      return null;
    }
  }

  /**
   * 把已经预览过的歌词保存到当前歌曲，并刷新播放会话。
   */
  static async applyContent(trackId: string, content: string): Promise<boolean> {
    if (trackId.length === 0 || content.trim().length === 0) {
      return false;
    }
    try {
      await LyricRepository.save(trackId, content, 'online');
      LyricService.clearCache(trackId);
      await PlayerService.get().reloadLyrics(trackId);
      LyricEvents.notify(trackId);
      return true;
    } catch (error) {
      Logger.error(TAG, `applyContent failed: ${JSON.stringify(error)}`);
      return false;
    }
  }

  static async downloadAndSave(trackId: string, info: MlLyricsInfo): Promise<boolean> {
    const fetched: LyricContent | null = await LyricSearchService.fetchContent(info);
    if (fetched === null) {
      return false;
    }
    return LyricSearchService.applyContent(trackId, fetched.content);
  }

  static formatLabel(info: MlLyricsInfo): string {
    const link: string = info.link.toLowerCase();
    if (link.indexOf('.trlc') >= 0) {
      return '双语 LRC';
    }
    if (link.indexOf('.lrc') >= 0) {
      return 'LRC';
    }
    if (link.indexOf('.txt') >= 0) {
      return 'TXT';
    }
    return '歌词';
  }

  static isLrcLink(info: MlLyricsInfo): boolean {
    return LyricSearchService.isLrc(info.link);
  }

  /** 简化版标题匹配分（对齐 LyricsSearch::calMatchValueByTitle + 评分加权）。 */
  static calMatchValue(songArtist: string, songTitle: string, info: MlLyricsInfo): number {
    const titleA: string = LyricSearchService.normalize(songTitle);
    const titleB: string = LyricSearchService.normalize(info.title);
    if (titleA.length === 0 || titleB.length === 0 || titleA !== titleB) {
      // 服务端已做匹配，标题不完全一致时仍给基础分，便于列表展示。
      let base: number = 40;
      if (LyricSearchService.isLrc(info.link)) {
        base += 10;
      }
      if (info.rateCount > 0) {
        base += info.rate - 3;
      }
      return base;
    }

    const artistA: string = LyricSearchService.normalize(songArtist);
    const artistB: string = LyricSearchService.normalize(info.artist);
    const isLrc: boolean = LyricSearchService.isLrc(info.link);
    let matchValue: number = 0;
    if (artistA.length > 0 && artistA === artistB) {
      matchValue = isLrc ? MATCH_OK + 20 : MATCH_OK;
    } else {
      matchValue = isLrc ? MATCH_OK - 10 : MATCH_OK - 30;
    }
    if (songTitle === info.title) {
      matchValue += 1;
    }
    if (songArtist === info.artist) {
      matchValue += 1;
    }
    if (LyricSearchService.isAscii(info.fileName())) {
      matchValue += 0.5;
    }
    if (info.rateCount > 0) {
      matchValue += info.rate - 3;
      if (info.rateCount > 5) {
        if (info.rate >= 4.8) {
          matchValue += 1;
        } else if (info.rate <= 3.0) {
          matchValue -= 1;
        }
      }
      matchValue += info.rateCount / 1000.0;
    }
    return matchValue;
  }

  private static normalize(text: string): string {
    return text.trim().toLowerCase().replace(/\s+/g, ' ');
  }

  private static isLrc(link: string): boolean {
    const lower: string = link.toLowerCase();
    return lower.indexOf('.lrc') >= 0 || lower.indexOf('.trlc') >= 0;
  }

  private static isAscii(text: string): boolean {
    for (let i = 0; i < text.length; i++) {
      if (text.charCodeAt(i) > 0x7F) {
        return false;
      }
    }
    return true;
  }

  private static decodeLyrics(raw: Uint8Array): string {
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
      Logger.warn(TAG, 'gb18030 decode failed');
      return utf8;
    }
  }
}
