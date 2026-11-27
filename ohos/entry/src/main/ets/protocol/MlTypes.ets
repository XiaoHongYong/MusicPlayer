/** 在线歌词搜索单条结果（对齐 RetLyrInfo / LrcSearchResult）。 */
export class MlLyricsInfo {
  artist: string = '';
  title: string = '';
  album: string = '';
  uploader: string = '';
  link: string = '';
  timeLength: number = 0;
  rate: number = 0;
  rateCount: number = 0;
  downloads: number = 0;
  matchValue: number = 0;

  fileName(): string {
    let name: string = this.artist;
    if (name.length > 0) {
      name += ' - ';
    }
    name += this.title.length > 0 ? this.title : 'lyrics';
    name = name.replace(/[\\/:*?"<>|]/g, '_');
    const ext: string = MlLyricsInfo.extensionOf(this.link);
    return name + ext;
  }

  private static extensionOf(url: string): string {
    const q: number = url.indexOf('?');
    const clean: string = q >= 0 ? url.substring(0, q) : url;
    const dot: number = clean.lastIndexOf('.');
    const slash: number = clean.lastIndexOf('/');
    if (dot > slash && dot >= 0) {
      return clean.substring(dot).toLowerCase();
    }
    return '.lrc';
  }
}

export class MlSearchResult {
  ok: boolean = false;
  resultCode: string = '';
  message: string = '';
  serverUrl: string = '';
  pageCount: number = 1;
  curPage: number = 0;
  files: MlLyricsInfo[] = [];
}
