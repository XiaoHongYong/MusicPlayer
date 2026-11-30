/** 首页底部主 Tab：音乐库 / 播放队列 / 播放历史。 */
export const HOME_TAB_KEY = 'homeTab';
export const HOME_TAB_LIBRARY = 0;
export const HOME_TAB_QUEUE = 1;
export const HOME_TAB_HISTORY = 2;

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

  /** 打开首页并切到指定主 Tab（侧栏 / 旧独立页入口共用）。 */
  static openHomeTab(tab: number): void {
    const clamped: number = tab < 0 ? 0 : (tab > 2 ? 2 : tab);
    AppStorage.setOrCreate(HOME_TAB_KEY, clamped);
  }
}
