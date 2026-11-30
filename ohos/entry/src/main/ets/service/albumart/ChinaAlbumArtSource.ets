import { AlbumArtHttp } from './AlbumArtHttp';
import { AlbumArtJson } from './AlbumArtJson';
import {
  AlbumArtImageData,
  AlbumArtSearchResult,
  IAlbumArtSource,
  MediaIdentity
} from './AlbumArtTypes';

const CHINA_UA: string =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
const NETEASE_REFERER: string = 'https://music.163.com/';

/**
 * 国内兜底：网易云 cloudsearch → 旧接口 → iTunes hk/tw/us。
 */
export class ChinaAlbumArtSource implements IAlbumArtSource {
  private errorText: string = '';

  name(): string {
    return 'China';
  }

  lastError(): string {
    return this.errorText;
  }

  async search(query: MediaIdentity): Promise<AlbumArtSearchResult[]> {
    const results: AlbumArtSearchResult[] = [];
    if (this.buildKeyword(query).length === 0) {
      return results;
    }
    if (query.album.trim().length > 0) {
      await this.searchNetease(query, 10, results);
    }
    if (results.length === 0) {
      await this.searchNetease(query, 1, results);
    }
    if (results.length === 0) {
      await this.searchITunes(query, query.album.trim().length === 0 ? 'song' : 'album', results);
    }
    if (results.length === 0 && query.album.trim().length > 0) {
      await this.searchITunes(query, 'song', results);
    }
    results.sort((a: AlbumArtSearchResult, b: AlbumArtSearchResult) => b.score - a.score);
    return results;
  }

  async downloadImage(item: AlbumArtSearchResult): Promise<AlbumArtImageData | null> {
    if (item.imageUrl.length === 0) {
      return null;
    }
    const referer: string = item.sourceName === 'Netease' ? NETEASE_REFERER : '';
    try {
      const bytes: Uint8Array = await AlbumArtHttp.getBytes(item.imageUrl, CHINA_UA, referer);
      if (bytes.length < 32) {
        this.errorText = `${item.sourceName}: empty image (${item.imageUrl})`;
        return null;
      }
      const ext: string = AlbumArtHttp.guessImageExt(bytes);
      if (ext === '.err') {
        this.errorText = `${item.sourceName}: not a picture (${item.imageUrl})`;
        return null;
      }
      const out = new AlbumArtImageData();
      out.bytes = bytes;
      out.ext = ext;
      this.errorText = '';
      return out;
    } catch (error) {
      this.errorText = `${error}`;
      return null;
    }
  }

  buildKeyword(query: MediaIdentity): string {
    if (query.artist.length > 0 && query.album.length > 0) {
      return `${query.artist} ${query.album}`.trim();
    }
    if (query.album.length > 0) {
      return query.album.trim();
    }
    if (query.artist.length > 0 && query.title.length > 0) {
      return `${query.artist} ${query.title}`.trim();
    }
    if (query.title.length > 0) {
      return query.title.trim();
    }
    return query.artist.trim();
  }

  private async searchNetease(query: MediaIdentity, type: number,
    results: AlbumArtSearchResult[]): Promise<boolean> {
    const keyword: string = this.buildKeyword(query);
    if (keyword.length === 0) {
      return false;
    }
    const quoted: string = encodeURIComponent(keyword);
    const urls: string[] = [
      `https://music.163.com/api/cloudsearch/pc?offset=0&limit=8&type=${type}&s=${quoted}`,
      `https://music.163.com/api/search/get/web?csrf_token=&offset=0&limit=8&type=${type}&s=${quoted}`
    ];
    const before: number = results.length;
    for (let i = 0; i < urls.length; i++) {
      try {
        const text: string = await AlbumArtHttp.getText(urls[i], CHINA_UA, NETEASE_REFERER);
        if (this.parseNeteaseSearch(text, query, type, results) && results.length > before) {
          return true;
        }
        if (this.errorText.indexOf('Netease') === 0) {
          continue;
        }
        break;
      } catch (error) {
        this.errorText = `${error}`;
      }
    }
    return results.length > before;
  }

  parseNeteaseSearch(body: string, query: MediaIdentity, type: number,
    results: AlbumArtSearchResult[]): boolean {
    const doc: Record<string, Object> | null = AlbumArtJson.parseObject(body);
    if (doc === null) {
      this.errorText = 'Netease: invalid JSON';
      return false;
    }
    if (AlbumArtJson.int(doc, 'code') !== 200) {
      this.errorText = `Netease API code ${AlbumArtJson.int(doc, 'code')}`;
      return false;
    }
    const result: Record<string, Object> | null = AlbumArtJson.obj(doc, 'result');
    if (result === null) {
      return false;
    }
    const before: number = results.length;
    if (type === 10) {
      const albums: Object[] = AlbumArtJson.arr(result, 'albums');
      for (let index = 0; index < albums.length; index++) {
        const item: Record<string, Object> | null = AlbumArtJson.asObject(albums[index]);
        if (item === null) {
          continue;
        }
        const album: string = AlbumArtJson.str(item, 'name');
        const pic: string = this.jsonPicUrl(item);
        const artist: string = this.neteaseArtistName(item);
        const score: number = this.matchScore(query, artist, album, '', 80 - index * 5);
        this.addImageResult(results, this.enlargeNeteasePic(pic), score, 'Netease');
      }
    } else {
      const songs: Object[] = AlbumArtJson.arr(result, 'songs');
      for (let index = 0; index < songs.length; index++) {
        const item: Record<string, Object> | null = AlbumArtJson.asObject(songs[index]);
        if (item === null) {
          continue;
        }
        const title: string = AlbumArtJson.str(item, 'name');
        const artist: string = this.neteaseArtistName(item);
        const albumFields: string[] = this.neteaseAlbumFields(item);
        const score: number = this.matchScore(query, artist, albumFields[0], title, 70 - index * 5);
        this.addImageResult(results, this.enlargeNeteasePic(albumFields[1]), score, 'Netease');
      }
    }
    this.errorText = '';
    return results.length > before;
  }

  private async searchITunes(query: MediaIdentity, entity: string,
    results: AlbumArtSearchResult[]): Promise<boolean> {
    const keyword: string = this.buildKeyword(query);
    if (keyword.length === 0) {
      return false;
    }
    const countries: string[] = ['hk', 'tw', 'us'];
    const beforeAll: number = results.length;
    for (let c = 0; c < countries.length; c++) {
      const country: string = countries[c];
      const url: string =
        `https://itunes.apple.com/search?media=music&limit=8&country=${country}` +
          `&entity=${entity}&term=${encodeURIComponent(keyword)}`;
      try {
        const text: string = await AlbumArtHttp.getText(url, CHINA_UA);
        const doc: Record<string, Object> | null = AlbumArtJson.parseObject(text);
        if (doc === null) {
          this.errorText = `iTunes ${country}: invalid JSON`;
          continue;
        }
        const arr: Object[] = AlbumArtJson.arr(doc, 'results');
        const before: number = results.length;
        for (let index = 0; index < arr.length; index++) {
          const item: Record<string, Object> | null = AlbumArtJson.asObject(arr[index]);
          if (item === null) {
            continue;
          }
          const artist: string = AlbumArtJson.str(item, 'artistName');
          const album: string = AlbumArtJson.str(item, 'collectionName');
          const title: string = AlbumArtJson.str(item, 'trackName');
          let pic: string = AlbumArtJson.str(item, 'artworkUrl100');
          if (pic.length === 0) {
            pic = AlbumArtJson.str(item, 'artworkUrl60');
          }
          const score: number = this.matchScore(query, artist, album, title, 75 - index * 5);
          this.addImageResult(results, this.enlargeITunesArtwork(pic), score, 'iTunes');
        }
        if (results.length > before) {
          this.errorText = '';
          return true;
        }
      } catch (error) {
        this.errorText = `${error}`;
      }
    }
    return results.length > beforeAll;
  }

  private matchScore(query: MediaIdentity, artist: string, album: string, title: string,
    base: number): number {
    let score: number = base;
    if (query.album.length > 0 && album.length > 0 &&
      query.album.toLowerCase() === album.toLowerCase()) {
      score += 30;
    }
    if (query.artist.length > 0 && artist.length > 0 &&
      query.artist.toLowerCase() === artist.toLowerCase()) {
      score += 20;
    }
    if (query.title.length > 0 && title.length > 0 &&
      query.title.toLowerCase() === title.toLowerCase()) {
      score += 10;
    }
    return score;
  }

  private toHttps(url: string): string {
    if (url.indexOf('http://') === 0) {
      return `https://${url.substring(7)}`;
    }
    return url;
  }

  private enlargeNeteasePic(url: string): string {
    let out: string = this.toHttps(url);
    if (out.length === 0) {
      return out;
    }
    if (out.indexOf('param=') < 0) {
      out += out.indexOf('?') < 0 ? '?param=500y500' : '&param=500y500';
    }
    return out;
  }

  private enlargeITunesArtwork(url: string): string {
    let out: string = url.replace('100x100bb', '600x600bb').replace('60x60bb', '600x600bb');
    return this.toHttps(out);
  }

  private jsonPicUrl(obj: Record<string, Object>): string {
    let pic: string = AlbumArtJson.str(obj, 'picUrl');
    if (pic.length === 0) {
      pic = AlbumArtJson.str(obj, 'blurPicUrl');
    }
    return pic;
  }

  private firstNamedArtist(obj: Record<string, Object>, key: string): string {
    const arr: Object[] = AlbumArtJson.arr(obj, key);
    if (arr.length === 0) {
      return '';
    }
    const first: Record<string, Object> | null = AlbumArtJson.asObject(arr[0]);
    if (first === null) {
      return '';
    }
    return AlbumArtJson.str(first, 'name');
  }

  private neteaseArtistName(item: Record<string, Object>): string {
    const artistObj: Record<string, Object> | null = AlbumArtJson.obj(item, 'artist');
    if (artistObj !== null) {
      const name: string = AlbumArtJson.str(artistObj, 'name');
      if (name.length > 0) {
        return name;
      }
    }
    let name: string = this.firstNamedArtist(item, 'artists');
    if (name.length > 0) {
      return name;
    }
    return this.firstNamedArtist(item, 'ar');
  }

  /** 返回 [album, pic]。 */
  private neteaseAlbumFields(item: Record<string, Object>): string[] {
    let album: string = '';
    let pic: string = '';
    const keys: string[] = ['album', 'al'];
    for (let i = 0; i < keys.length; i++) {
      const obj: Record<string, Object> | null = AlbumArtJson.obj(item, keys[i]);
      if (obj === null) {
        continue;
      }
      if (album.length === 0) {
        album = AlbumArtJson.str(obj, 'name');
      }
      if (pic.length === 0) {
        pic = this.jsonPicUrl(obj);
      }
    }
    return [album, pic];
  }

  private addImageResult(results: AlbumArtSearchResult[], imageUrl: string, score: number,
    sourceName: string): void {
    if (imageUrl.length === 0) {
      return;
    }
    const url: string = this.toHttps(imageUrl);
    for (let i = 0; i < results.length; i++) {
      if (results[i].imageUrl === url) {
        if (score > results[i].score) {
          results[i].score = score;
        }
        return;
      }
    }
    const item = new AlbumArtSearchResult();
    item.score = score;
    item.imageUrl = url;
    item.sourceName = sourceName;
    results.push(item);
  }
}
