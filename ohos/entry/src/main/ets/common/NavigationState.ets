/**
 * 页面之间传递少量临时参数。比 router 参数更直接，也避免 ArkTS 对动态参数类型的限制。
 */
export class NavigationState {
  static pendingTrackId: string = '';
  static collectionType: string = '';
  static collectionName: string = '';
  static playlistId: string = '';
  static lyricSearchTrackId: string = '';
  static lyricSearchArtist: string = '';
  static lyricSearchTitle: string = '';
}
