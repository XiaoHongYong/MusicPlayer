/**
 * 音乐库中的一首歌曲。封面使用应用沙箱内的缩略图文件路径。
 */
export class Track {
  id: string = '';
  title: string = '';
  artist: string = '';
  album: string = '';
  albumArtist: string = '';
  duration: number = 0;
  filePath: string = '';
  sourceUri: string = '';
  /** 局域网同步音频键（media:{id} / path:… / musicHash），空表示本地导入。 */
  syncFileId: string = '';
  /** 局域网同步外置封面键（cover:{id}），空表示无目录级封面可拉。 */
  syncCoverFileId: string = '';
  fileSize: number = 0;
  coverPath: string = '';
  favorite: boolean = false;
  rating: number = 0;
  playCount: number = 0;
  lastPlayed: number = 0;
  addedAt: number = 0;
  trackNo: number = 0;
  missing: boolean = false;
}

export function trackTitle(track: Track): string {
  return track.title.length > 0 ? track.title : '未知歌曲';
}

export function trackArtist(track: Track): string {
  return track.artist.length > 0 ? track.artist : '未知艺术家';
}

export function trackAlbum(track: Track): string {
  return track.album.length > 0 ? track.album : '未知专辑';
}

export class AlbumInfo {
  name: string = '';
  artist: string = '';
  trackCount: number = 0;
  coverPath: string = '';
  duration: number = 0;
}

export class ArtistInfo {
  name: string = '';
  trackCount: number = 0;
  coverPath: string = '';
}

export class PlaylistInfo {
  id: string = '';
  name: string = '';
  trackCount: number = 0;
  coverPath: string = '';
  createdAt: number = 0;
  updatedAt: number = 0;
}

export class PlayHistoryEntry {
  id: number = 0;
  track: Track = new Track();
  playedAt: number = 0;
}

/** 按自然日分组的播放历史。 */
export class PlayHistoryDay {
  dateKey: string = '';
  label: string = '';
  entries: PlayHistoryEntry[] = [];
}

export enum TrackSort {
  TITLE = 'title',
  ARTIST = 'artist',
  ADDED = 'added',
  ALBUM = 'album'
}
