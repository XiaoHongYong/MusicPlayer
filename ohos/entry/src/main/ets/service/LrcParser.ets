import { LyricDocument, LyricLine, LyricWord } from '../model/Lyric';

class TimedText {
  timeMs: number = 0;
  text: string = '';
  words: LyricWord[] = [];
}

const TIME_TAG: RegExp = /\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]/g;
const WORD_TAG: RegExp = /<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>/g;
const META_TAG: RegExp = /^\[(ti|ar|al|by|offset|length|re|ve|au):(.*)\]$/i;

function parseFraction(fraction: string): number {
  if (fraction.length === 0) {
    return 0;
  }
  if (fraction.length === 1) {
    return parseInt(fraction, 10) * 100;
  }
  if (fraction.length === 2) {
    return parseInt(fraction, 10) * 10;
  }
  return parseInt(fraction.substring(0, 3), 10);
}

function parseTimeParts(minText: string, secText: string, fracText: string): number {
  const minutes: number = parseInt(minText, 10);
  const seconds: number = parseInt(secText, 10);
  const fraction: number = parseFraction(fracText === undefined ? '' : fracText);
  return minutes * 60000 + seconds * 1000 + fraction;
}

/**
 * 解析 Enhanced LRC：`word1<mm:ss.xx>word2<...>`；无尖括号则返回空 words。
 * 对齐桌面 MediaTags/LrcParser.cpp::eatFrag。
 */
function parseEnhancedWords(rawText: string, lineBeginMs: number): LyricWord[] {
  WORD_TAG.lastIndex = 0;
  if (!WORD_TAG.test(rawText)) {
    return [];
  }
  WORD_TAG.lastIndex = 0;
  const words: LyricWord[] = [];
  let cursor: number = 0;
  let beginMs: number = lineBeginMs;
  let match: RegExpExecArray | null = WORD_TAG.exec(rawText);
  while (match !== null) {
    const piece: string = rawText.substring(cursor, match.index);
    const endMs: number = parseTimeParts(match[1], match[2], match[3] === undefined ? '' : match[3]);
    words.push(new LyricWord(beginMs, endMs, piece));
    beginMs = endMs;
    cursor = match.index + match[0].length;
    match = WORD_TAG.exec(rawText);
  }
  if (cursor < rawText.length) {
    words.push(new LyricWord(beginMs, -1, rawText.substring(cursor)));
  }
  return words;
}

function plainFromWords(words: LyricWord[], fallback: string): string {
  if (words.length === 0) {
    return fallback;
  }
  let out: string = '';
  for (const word of words) {
    out += word.text;
  }
  return out.trim().length > 0 ? out : fallback;
}

/**
 * LRC 解析。支持一行多个时间标签、双语歌词（相同时间的两行合并）、
 * Enhanced LRC 逐字/逐词标签，以及没有时间标签的纯文本歌词。
 */
export class LrcParser {
  static parse(content: string): LyricDocument {
    const document = new LyricDocument();
    document.raw = content;
    const lines: string[] = content.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
    const timed: TimedText[] = [];
    const plain: string[] = [];
    let tagOffset: number = 0;

    for (const rawLine of lines) {
      const line: string = rawLine.trim();
      if (line.length === 0) {
        continue;
      }
      const meta: RegExpMatchArray | null = line.match(META_TAG);
      if (meta !== null) {
        if (meta[1].toLowerCase() === 'offset') {
          const parsed: number = parseInt(meta[2].trim(), 10);
          if (!Number.isNaN(parsed)) {
            tagOffset = parsed;
          }
        }
        continue;
      }

      TIME_TAG.lastIndex = 0;
      let match: RegExpExecArray | null = TIME_TAG.exec(line);
      if (match === null) {
        plain.push(line);
        continue;
      }
      const times: number[] = [];
      let textStart: number = 0;
      while (match !== null) {
        times.push(parseTimeParts(match[1], match[2], match[3] === undefined ? '' : match[3]));
        textStart = match.index + match[0].length;
        match = TIME_TAG.exec(line);
      }
      const text: string = line.substring(textStart);
      if (text.trim().length === 0) {
        continue;
      }
      for (const time of times) {
        const entry = new TimedText();
        entry.timeMs = time + tagOffset;
        entry.words = parseEnhancedWords(text, entry.timeMs);
        entry.text = plainFromWords(entry.words, text.trim());
        timed.push(entry);
      }
    }

    if (timed.length === 0) {
      document.synced = false;
      for (const text of plain) {
        document.lines.push(new LyricLine(0, text, ''));
      }
      return document;
    }

    timed.sort((a: TimedText, b: TimedText): number => a.timeMs - b.timeMs);
    document.synced = true;
    let last: LyricLine | null = null;
    for (const entry of timed) {
      if (last !== null && Math.abs(entry.timeMs - last.timeMs) <= 10) {
        // 同一时间的第二行通常是对应译文（译文一般无逐字）。
        if (last.translation.length === 0) {
          last.translation = entry.text;
        } else {
          last.translation = `${last.translation}\n${entry.text}`;
        }
      } else {
        const line = new LyricLine(entry.timeMs, entry.text, '', entry.words);
        document.lines.push(line);
        last = line;
      }
    }
    return document;
  }

  /**
   * 生成系统 AVSession / 桌面歌词可用的简单 LRC。
   * 官方只认「时间标签 + 单行文本」，重复时间戳、Enhanced 逐字标签都会导致系统解析失败。
   * 这里只输出已解析后的原文行，并把用户偏移折进时间戳。
   */
  static toSimpleLrc(document: LyricDocument): string {
    if (!document.synced || document.lines.length === 0) {
      return '';
    }
    const parts: string[] = [];
    for (const line of document.lines) {
      const text: string = line.text.trim();
      if (text.length === 0) {
        continue;
      }
      const ms: number = Math.max(0, line.timeMs + document.offsetMs);
      parts.push(`${LrcParser.formatTimeTag(ms)}${text}`);
    }
    const out: string = parts.join('\n');
    // AVMetadata.lyric 上限 40960 字节；超长时截断，避免整段元数据设置失败。
    if (out.length > 20000) {
      return out.substring(0, 20000);
    }
    return out;
  }

  private static formatTimeTag(ms: number): string {
    const total: number = Math.max(0, Math.floor(ms));
    const minutes: number = Math.floor(total / 60000);
    const seconds: number = Math.floor((total % 60000) / 1000);
    const hundredths: number = Math.floor((total % 1000) / 10);
    return `[${LrcParser.pad2(minutes)}:${LrcParser.pad2(seconds)}.${LrcParser.pad2(hundredths)}]`;
  }

  private static pad2(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  /**
   * 返回当前时间对应的歌词行号，之前没有歌词时返回 -1。
   */
  static indexAt(document: LyricDocument, positionMs: number): number {
    if (!document.synced || document.lines.length === 0) {
      return -1;
    }
    const time: number = positionMs - document.offsetMs;
    let low: number = 0;
    let high: number = document.lines.length - 1;
    let result: number = -1;
    while (low <= high) {
      const middle: number = Math.floor((low + high) / 2);
      if (document.lines[middle].timeMs <= time) {
        result = middle;
        low = middle + 1;
      } else {
        high = middle - 1;
      }
    }
    return result;
  }

  /** 当前行内已唱到的最后一个字下标；无逐字时返回 -1。 */
  static wordIndexAt(line: LyricLine, positionMs: number, offsetMs: number): number {
    if (line.words.length === 0) {
      return -1;
    }
    const time: number = positionMs - offsetMs;
    let result: number = -1;
    for (let i = 0; i < line.words.length; i++) {
      if (line.words[i].timeMs <= time) {
        result = i;
      } else {
        break;
      }
    }
    return result;
  }
}
