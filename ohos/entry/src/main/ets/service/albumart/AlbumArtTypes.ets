/**
 * 在线封面搜索共用类型，对齐桌面 IAlbumArtSource / MediaIdentity。
 */

export class MediaIdentity {
  artist: string = '';
  album: string = '';
  title: string = '';

  constructor(artist: string = '', album: string = '', title: string = '') {
    this.artist = artist;
    this.album = album;
    this.title = title;
  }
}

export class AlbumArtSearchResult {
  score: number = 0;
  releaseId: string = '';
  imageUrl: string = '';
  sourceName: string = '';
}

export class AlbumArtImageData {
  bytes: Uint8Array = new Uint8Array(0);
  ext: string = '.jpg';
}

export interface IAlbumArtSource {
  name(): string;
  lastError(): string;
  search(query: MediaIdentity): Promise<AlbumArtSearchResult[]>;
  downloadImage(item: AlbumArtSearchResult): Promise<AlbumArtImageData | null>;
}
