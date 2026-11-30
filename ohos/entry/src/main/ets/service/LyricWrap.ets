import { MeasureText } from '@kit.ArkUI';
import { LyricLine, LyricWord } from '../model/Lyric';

/** 一行歌词按最大字号切出的一段（原文或译文）。 */
export class LyricTextSegment {
  text: string = '';
  words: LyricWord[] = [];
  /** 在原始 LyricLine.words 中的起始下标，用于逐字高亮。 */
  wordOffset: number = 0;

  constructor(text: string, words: LyricWord[] = [], wordOffset: number = 0) {
    this.text = text;
    this.words = words;
    this.wordOffset = wordOffset;
  }
}

/** 一行原始歌词的预切分结果。 */
export class WrappedLyricLine {
  primary: LyricTextSegment[] = [];
  translation: LyricTextSegment[] = [];
}

/**
 * 按「当前行最大字号」预切分歌词，避免切行时字号变大导致重新换行。
 * 测量用 Bold（当前行字重），宽度单位为 vp。
 */
export class LyricWrap {
  /** 测量文本宽度（vp）。fontSize 与 Text.fontSize 同为 fp。 */
  static measureWidthVp(text: string, fontSize: number, bold: boolean = true): number {
    if (text.length === 0) {
      return 0;
    }
    const widthPx: number = MeasureText.measureText({
      textContent: text,
      fontSize: fontSize,
      fontWeight: bold ? FontWeight.Bold : FontWeight.Normal
    });
    return px2vp(widthPx);
  }

  private static isBreakChar(ch: string): boolean {
    if (ch.length === 0) {
      return false;
    }
    const code: number = ch.charCodeAt(0);
    return code >= 256 || ch === ' ' || ch === '\t';
  }

  /**
   * 按像素宽切分纯文本；对齐桌面 wrapWords：优先在空格/CJK 处断行。
   */
  static wrapPlainText(text: string, maxWidthVp: number, fontSize: number): string[] {
    const normalized: string = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    if (normalized.length === 0) {
      return [''];
    }
    const paragraphs: string[] = normalized.split('\n');
    const out: string[] = [];
    for (const paragraph of paragraphs) {
      if (paragraph.length === 0) {
        out.push('');
        continue;
      }
      // 短句或未超宽：不切。
      if (paragraph.length <= 10 || LyricWrap.measureWidthVp(paragraph, fontSize) <= maxWidthVp) {
        out.push(paragraph);
        continue;
      }
      let lineBeg: number = 0;
      let lastBreak: number = -1;
      let width: number = 0;
      let i: number = 0;
      while (i < paragraph.length) {
        const ch: string = paragraph.charAt(i);
        width += LyricWrap.measureWidthVp(ch, fontSize);
        if (LyricWrap.isBreakChar(ch)) {
          lastBreak = i;
        }
        if (width > maxWidthVp && i - lineBeg >= 10) {
          let end: number = i;
          if (lastBreak >= lineBeg) {
            end = lastBreak + 1;
          }
          if (end <= lineBeg) {
            end = i + 1;
          }
          out.push(paragraph.substring(lineBeg, end));
          lineBeg = end;
          lastBreak = -1;
          width = 0;
          i = lineBeg;
          continue;
        }
        i += 1;
      }
      if (lineBeg < paragraph.length) {
        out.push(paragraph.substring(lineBeg));
      }
    }
    return out.length > 0 ? out : [''];
  }

  /**
   * 按词边界切分 Enhanced 行；单词过长时再按字符切。
   */
  static wrapWords(words: LyricWord[], maxWidthVp: number, fontSize: number): LyricTextSegment[] {
    if (words.length === 0) {
      return [];
    }
    const segments: LyricTextSegment[] = [];
    let bucket: LyricWord[] = [];
    let bucketText: string = '';
    let bucketWidth: number = 0;
    let wordOffset: number = 0;

    const flush = (): void => {
      if (bucket.length === 0) {
        return;
      }
      segments.push(new LyricTextSegment(bucketText, bucket.slice(), wordOffset));
      wordOffset += bucket.length;
      bucket = [];
      bucketText = '';
      bucketWidth = 0;
    };

    let i: number = 0;
    while (i < words.length) {
      const word: LyricWord = words[i];
      const piece: string = word.text;
      const pieceWidth: number = LyricWrap.measureWidthVp(piece, fontSize);
      if (bucket.length === 0) {
        if (pieceWidth <= maxWidthVp || piece.length <= 1) {
          bucket.push(word);
          bucketText = piece;
          bucketWidth = pieceWidth;
          i += 1;
        } else {
          // 单词过长：拆成字符段，保留同一时间戳。
          const parts: string[] = LyricWrap.wrapPlainText(piece, maxWidthVp, fontSize);
          for (const part of parts) {
            segments.push(new LyricTextSegment(part, [new LyricWord(word.timeMs, word.endMs, part)], wordOffset));
          }
          wordOffset += 1;
          i += 1;
        }
        continue;
      }
      if (bucketWidth + pieceWidth <= maxWidthVp) {
        bucket.push(word);
        bucketText += piece;
        bucketWidth += pieceWidth;
        i += 1;
      } else {
        flush();
      }
    }
    flush();
    return segments;
  }

  static wrapLine(
    line: LyricLine,
    primaryWidthVp: number,
    primaryFontSize: number,
    translationWidthVp: number,
    translationFontSize: number
  ): WrappedLyricLine {
    const wrapped = new WrappedLyricLine();
    // 略留余量，避免 MeasureText 与实际 Text 布局的细微差异导致仍溢出。
    const width: number = Math.max(40, primaryWidthVp * 0.98);
    if (line.words.length > 0) {
      wrapped.primary = LyricWrap.wrapWords(line.words, width, primaryFontSize);
      if (wrapped.primary.length === 0) {
        wrapped.primary = [new LyricTextSegment(line.text)];
      }
    } else {
      const parts: string[] = LyricWrap.wrapPlainText(line.text, width, primaryFontSize);
      for (const part of parts) {
        wrapped.primary.push(new LyricTextSegment(part));
      }
    }
    if (line.translation.length > 0) {
      const transWidth: number = Math.max(40, translationWidthVp * 0.98);
      const parts: string[] = LyricWrap.wrapPlainText(line.translation, transWidth, translationFontSize);
      for (const part of parts) {
        wrapped.translation.push(new LyricTextSegment(part));
      }
    }
    return wrapped;
  }

  static wrapDocument(
    lines: LyricLine[],
    primaryWidthVp: number,
    primaryFontSize: number,
    translationWidthVp: number,
    translationFontSize: number
  ): WrappedLyricLine[] {
    const out: WrappedLyricLine[] = [];
    for (const line of lines) {
      out.push(LyricWrap.wrapLine(line, primaryWidthVp, primaryFontSize, translationWidthVp, translationFontSize));
    }
    return out;
  }
}
