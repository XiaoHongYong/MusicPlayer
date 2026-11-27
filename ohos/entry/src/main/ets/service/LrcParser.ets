import { LyricDocument, LyricLine } from '../model/Lyric';

class TimedText {
  timeMs: number = 0;
  text: string = '';
}

const TIME_TAG: RegExp = /\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]/g;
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

/**
 * LRC 解析。支持一行多个时间标签、双语歌词（相同时间的两行合并）、
 * 以及没有时间标签的纯文本歌词。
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
        const minutes: number = parseInt(match[1], 10);
        const seconds: number = parseInt(match[2], 10);
        const fraction: number = parseFraction(match[3] === undefined ? '' : match[3]);
        times.push(minutes * 60000 + seconds * 1000 + fraction);
        textStart = match.index + match[0].length;
        match = TIME_TAG.exec(line);
      }
      const text: string = line.substring(textStart).trim();
      if (text.length === 0) {
        continue;
      }
      for (const time of times) {
        const entry = new TimedText();
        entry.timeMs = time + tagOffset;
        entry.text = text;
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
        // 同一时间的第二行通常是对应译文。
        if (last.translation.length === 0) {
          last.translation = entry.text;
        } else {
          last.translation = `${last.translation}\n${entry.text}`;
        }
      } else {
        const line = new LyricLine(entry.timeMs, entry.text, '');
        document.lines.push(line);
        last = line;
      }
    }
    return document;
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
}
