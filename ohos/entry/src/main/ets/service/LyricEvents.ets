/**
 * 歌词变更通知：自动下载、标记无歌词、手动应用后刷新歌词面板。
 */
export type LyricChangeListener = (trackId: string) => void;

export class LyricEvents {
  private static listeners: LyricChangeListener[] = [];

  static subscribe(listener: LyricChangeListener): void {
    if (LyricEvents.listeners.indexOf(listener) < 0) {
      LyricEvents.listeners.push(listener);
    }
  }

  static unsubscribe(listener: LyricChangeListener): void {
    const index: number = LyricEvents.listeners.indexOf(listener);
    if (index >= 0) {
      LyricEvents.listeners.splice(index, 1);
    }
  }

  static notify(trackId: string): void {
    const snapshot: LyricChangeListener[] = LyricEvents.listeners.slice(0);
    for (const listener of snapshot) {
      try {
        listener(trackId);
      } catch (_error) {
        // 单个页面刷新失败不应影响其他页面。
      }
    }
  }
}
