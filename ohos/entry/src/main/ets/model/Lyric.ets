/**
 * 一行歌词。双语歌词的译文放在 translation 中。
 */
export class LyricLine {
  timeMs: number = 0;
  text: string = '';
  translation: string = '';

  constructor(timeMs: number, text: string, translation: string) {
    this.timeMs = timeMs;
    this.text = text;
    this.translation = translation;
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
