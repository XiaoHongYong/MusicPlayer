import { AlbumArtHttp } from './AlbumArtHttp';
import { AlbumArtJson } from './AlbumArtJson';
import { AlbumArtQuery } from './AlbumArtQuery';
import {
  AlbumArtImageData,
  AlbumArtSearchResult,
  IAlbumArtSource,
  MediaIdentity
} from './AlbumArtTypes';

const MB_UA: string = 'MusicPlayer/1.0.0 ( https://www.crintsoft.com/music-player )';

/**
 * MusicBrainz 搜 release/recording，Cover Art Archive 下 front-500。
 */
export class MusicBrainzAlbumArtSource implements IAlbumArtSource {
  private errorText: string = '';

  name(): string {
    return 'MusicBrainz';
  }

  lastError(): string {
    return this.errorText;
  }

  async search(query: MediaIdentity): Promise<AlbumArtSearchResult[]> {
    const results: AlbumArtSearchResult[] = [];
    if (AlbumArtQuery.isEmpty(query)) {
      return results;
    }
    if (query.album.trim().length > 0) {
      await this.searchReleases(query, results);
    }
    if (results.length === 0 && query.title.trim().length > 0) {
      await this.searchRecordings(query, results);
    }
    results.sort((a: AlbumArtSearchResult, b: AlbumArtSearchResult) => b.score - a.score);
    return results;
  }

  async downloadImage(item: AlbumArtSearchResult): Promise<AlbumArtImageData | null> {
    if (item.imageUrl.length === 0) {
      return null;
    }
    try {
      const bytes: Uint8Array = await AlbumArtHttp.getBytes(item.imageUrl, MB_UA);
      if (bytes.length < 32) {
        this.errorText = `Cover Art Archive: empty image (${item.imageUrl})`;
        return null;
      }
      const ext: string = AlbumArtHttp.guessImageExt(bytes);
      if (ext === '.err') {
        this.errorText = `Cover Art Archive: not a picture (${item.imageUrl})`;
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

  static luceneEscape(text: string): string {
    let out: string = '';
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if ('+-&|!(){}[]^"~*?:\\/'.indexOf(ch) >= 0) {
        out += '\\';
      }
      out += ch;
    }
    return out;
  }

  private async searchReleases(query: MediaIdentity, results: AlbumArtSearchResult[]): Promise<void> {
    const lucene: string = this.buildReleaseQuery(query);
    if (lucene.length === 0) {
      return;
    }
    const url: string =
      `https://musicbrainz.org/ws/2/release/?query=${encodeURIComponent(lucene)}&fmt=json&limit=8`;
    const doc: Record<string, Object> | null = await this.fetchJson(url);
    if (doc === null) {
      return;
    }
    const releases: Object[] = AlbumArtJson.arr(doc, 'releases');
    for (let i = 0; i < releases.length; i++) {
      const item: Record<string, Object> | null = AlbumArtJson.asObject(releases[i]);
      if (item === null) {
        continue;
      }
      const id: string = AlbumArtJson.str(item, 'id');
      const title: string = AlbumArtJson.str(item, 'title');
      const artistName: string = this.firstArtistName(item);
      const score: number = this.refineScore(AlbumArtJson.int(item, 'score'), query, title, artistName);
      this.addReleaseResult(results, id, score);
    }
  }

  private async searchRecordings(query: MediaIdentity, results: AlbumArtSearchResult[]): Promise<void> {
    const lucene: string = this.buildRecordingQuery(query);
    if (lucene.length === 0) {
      return;
    }
    const url: string =
      `https://musicbrainz.org/ws/2/recording/?query=${encodeURIComponent(lucene)}&fmt=json&limit=8`;
    const doc: Record<string, Object> | null = await this.fetchJson(url);
    if (doc === null) {
      return;
    }
    const recordings: Object[] = AlbumArtJson.arr(doc, 'recordings');
    for (let r = 0; r < recordings.length; r++) {
      const rec: Record<string, Object> | null = AlbumArtJson.asObject(recordings[r]);
      if (rec === null) {
        continue;
      }
      const recScore: number = AlbumArtJson.int(rec, 'score');
      const artistName: string = this.firstArtistName(rec);
      const releases: Object[] = AlbumArtJson.arr(rec, 'releases');
      for (let index = 0; index < releases.length; index++) {
        const rel: Record<string, Object> | null = AlbumArtJson.asObject(releases[index]);
        if (rel === null) {
          continue;
        }
        const id: string = AlbumArtJson.str(rel, 'id');
        const title: string = AlbumArtJson.str(rel, 'title');
        const score: number = this.refineScore(recScore - index, query, title, artistName);
        this.addReleaseResult(results, id, score);
      }
    }
  }

  private buildReleaseQuery(query: MediaIdentity): string {
    let q: string = '';
    if (query.album.length > 0) {
      q += `release:"${MusicBrainzAlbumArtSource.luceneEscape(query.album)}"`;
    }
    if (query.artist.length > 0) {
      if (q.length > 0) {
        q += ' AND ';
      }
      q += `artist:"${MusicBrainzAlbumArtSource.luceneEscape(query.artist)}"`;
    }
    return q;
  }

  private buildRecordingQuery(query: MediaIdentity): string {
    let q: string = '';
    if (query.title.length > 0) {
      q += `recording:"${MusicBrainzAlbumArtSource.luceneEscape(query.title)}"`;
    }
    if (query.artist.length > 0) {
      if (q.length > 0) {
        q += ' AND ';
      }
      q += `artist:"${MusicBrainzAlbumArtSource.luceneEscape(query.artist)}"`;
    }
    return q;
  }

  private refineScore(mbScore: number, query: MediaIdentity, releaseTitle: string, artistName: string): number {
    let score: number = mbScore;
    if (query.album.length > 0 && releaseTitle.length > 0 &&
      query.album.toLowerCase() === releaseTitle.toLowerCase()) {
      score += 30;
    }
    if (query.artist.length > 0 && artistName.length > 0 &&
      query.artist.toLowerCase() === artistName.toLowerCase()) {
      score += 20;
    }
    return score;
  }

  private firstArtistName(obj: Record<string, Object>): string {
    const credit: Object[] = AlbumArtJson.arr(obj, 'artist-credit');
    if (credit.length === 0) {
      return '';
    }
    const first: Record<string, Object> | null = AlbumArtJson.asObject(credit[0]);
    if (first === null) {
      return '';
    }
    const name: string = AlbumArtJson.str(first, 'name');
    if (name.length > 0) {
      return name;
    }
    const artist: Record<string, Object> | null = AlbumArtJson.obj(first, 'artist');
    if (artist === null) {
      return '';
    }
    return AlbumArtJson.str(artist, 'name');
  }

  private addReleaseResult(results: AlbumArtSearchResult[], releaseId: string, score: number): void {
    if (releaseId.length === 0) {
      return;
    }
    for (let i = 0; i < results.length; i++) {
      if (results[i].releaseId === releaseId) {
        if (score > results[i].score) {
          results[i].score = score;
        }
        return;
      }
    }
    const item = new AlbumArtSearchResult();
    item.score = score;
    item.releaseId = releaseId;
    item.imageUrl = `https://coverartarchive.org/release/${releaseId}/front-500`;
    item.sourceName = this.name();
    results.push(item);
  }

  private async fetchJson(url: string): Promise<Record<string, Object> | null> {
    try {
      const text: string = await AlbumArtHttp.getText(url, MB_UA);
      const doc: Record<string, Object> | null = AlbumArtJson.parseObject(text);
      if (doc === null) {
        this.errorText = 'MusicBrainz: invalid JSON';
        return null;
      }
      this.errorText = '';
      return doc;
    } catch (error) {
      this.errorText = `${error}`;
      return null;
    }
  }
}
