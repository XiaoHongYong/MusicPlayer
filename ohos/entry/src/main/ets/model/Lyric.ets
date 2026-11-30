/** Enhanced LRC 字/词片段：timeMs 为起始，endMs<0 表示未知。 */
export class LyricWord {
  timeMs: number = 0;
  endMs: number = -1;
  text: string = '';

  constructor(timeMs: number, endMs: number, text: string) {
    this.timeMs = timeMs;
    this.endMs = endMs;
    this.text = text;
  }
}

/**
 * 一行歌词。双语歌词的译文放在 translation 中；words 有值时为逐字/逐词。
 */
export class LyricLine {
  timeMs: number = 0;
  text: string = '';
  translation: string = '';
  words: LyricWord[] = [];

  constructor(timeMs: number, text: string, translation: string, words: LyricWord[] = []) {
    this.timeMs = timeMs;
    this.text = text;
    this.translation = translation;
    this.words = words;
  }
}

export class LyricDocument {
  lines: LyricLine[] = [];
  offsetMs: number = 0;
  synced: boolean = false;
  raw: string = '';

  isEmpty(): boolean {
    return this.lines.length === 0;
  }
}

export class LyricRecord {
  trackId: string = '';
  content: string = '';
  offsetMs: number = 0;
  source: string = '';
  updatedAt: number = 0;
}

/** 曲库内按歌词正文搜索的命中项。 */
export class LyricSearchHit {
  trackId: string = '';
  title: string = '';
  artist: string = '';
  coverPath: string = '';
  snippet: string = '';
}
