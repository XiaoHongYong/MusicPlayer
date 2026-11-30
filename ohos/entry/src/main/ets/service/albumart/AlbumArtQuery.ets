import { MediaIdentity } from './AlbumArtTypes';

/**
 * 从曲目元数据 / 文件名提取搜索候选，对齐桌面 extractMediaIdentityCandidates（简化文件夹启发式）。
 */
export class AlbumArtQuery {
  static normalizeField(text: string): string {
    return text.trim().toLowerCase().replace(/\s+/g, ' ');
  }

  static historyKey(id: MediaIdentity): string {
    const artist: string = AlbumArtQuery.normalizeField(id.artist);
    const album: string = AlbumArtQuery.normalizeField(id.album);
    const title: string = AlbumArtQuery.normalizeField(id.title);
    if (album.length > 0) {
      return `${artist}|${album}`;
    }
    if (artist.length > 0 || title.length > 0) {
      return `${artist}|${title}`;
    }
    return '';
  }

  static isEmpty(id: MediaIdentity): boolean {
    return id.artist.length === 0 && id.album.length === 0 && id.title.length === 0;
  }

  static equals(a: MediaIdentity, b: MediaIdentity): boolean {
    return a.artist.toLowerCase() === b.artist.toLowerCase() &&
      a.album.toLowerCase() === b.album.toLowerCase() &&
      a.title.toLowerCase() === b.title.toLowerCase();
  }

  static extractCandidates(artist: string, album: string, title: string, filePath: string): MediaIdentity[] {
    const out: MediaIdentity[] = [];
    const tagArtist: string = artist.trim();
    const tagAlbum: string = album.trim();
    const tagTitle: string = title.trim();

    let fileArtist: string = '';
    let fileTitle: string = '';
    AlbumArtQuery.parseArtistTitleFromPath(filePath, (a: string, t: string) => {
      fileArtist = a;
      fileTitle = AlbumArtQuery.stripTrackPrefix(t);
    });

    // 1. 标签 artist + album
    if (tagArtist.length > 0 && tagAlbum.length > 0) {
      AlbumArtQuery.addCandidate(out, new MediaIdentity(tagArtist, tagAlbum, tagTitle));
    }

    // 2. 标签 artist + title（无专辑或作补充）
    if (tagArtist.length > 0 && tagTitle.length > 0) {
      AlbumArtQuery.addCandidate(out, new MediaIdentity(tagArtist, '', tagTitle));
    }

    // 3. 文件名 Artist - Title
    if (fileArtist.length > 0 && fileTitle.length > 0) {
      AlbumArtQuery.addCandidate(out, new MediaIdentity(fileArtist, tagAlbum, fileTitle));
      if (tagAlbum.length > 0) {
        AlbumArtQuery.addCandidate(out, new MediaIdentity(fileArtist, '', fileTitle));
      }
    }

    // 4. 仅专辑名
    if (tagAlbum.length > 0) {
      AlbumArtQuery.addCandidate(out, new MediaIdentity(tagArtist, tagAlbum, tagTitle));
    }

    return out;
  }

  private static addCandidate(out: MediaIdentity[], id: MediaIdentity): void {
    const artist: string = id.artist.trim();
    const album: string = id.album.trim();
    const title: string = id.title.trim();
    if (album.length === 0 && (artist.length === 0 || title.length === 0)) {
      return;
    }
    const next = new MediaIdentity(artist, album, title);
    for (let i = 0; i < out.length; i++) {
      if (AlbumArtQuery.equals(out[i], next)) {
        return;
      }
    }
    out.push(next);
  }

  private static stripTrackPrefix(title: string): string {
    let i: number = 0;
    while (i < title.length && title.charCodeAt(i) >= 48 && title.charCodeAt(i) <= 57) {
      i++;
    }
    if (i === 0 || i > 3) {
      return title;
    }
    let j: number = i;
    while (j < title.length) {
      const ch: string = title.charAt(j);
      if (ch === ' ' || ch === '.' || ch === '-' || ch === '_') {
        j++;
        continue;
      }
      break;
    }
    if (j > i && j < title.length) {
      return title.substring(j).trim();
    }
    return title;
  }

  private static parseArtistTitleFromPath(filePath: string,
    out: (artist: string, title: string) => void): void {
    if (filePath.length === 0) {
      out('', '');
      return;
    }
    let name: string = filePath;
    const slash: number = Math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'));
    if (slash >= 0) {
      name = name.substring(slash + 1);
    }
    const dot: number = name.lastIndexOf('.');
    if (dot > 0) {
      name = name.substring(0, dot);
    }
    const sep: number = name.indexOf(' - ');
    if (sep <= 0 || sep + 3 >= name.length) {
      out('', '');
      return;
    }
    out(name.substring(0, sep).trim(), name.substring(sep + 3).trim());
  }
}
