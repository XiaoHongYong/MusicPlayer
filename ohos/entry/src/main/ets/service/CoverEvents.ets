/**
 * 封面变更通知：在线下载 / 内嵌抽取后刷新播放页与 AVSession。
 */
export type CoverChangeListener = (trackId: string) => void;

export class CoverEvents {
  private static listeners: CoverChangeListener[] = [];

  static subscribe(listener: CoverChangeListener): void {
    if (CoverEvents.listeners.indexOf(listener) < 0) {
      CoverEvents.listeners.push(listener);
    }
  }

  static unsubscribe(listener: CoverChangeListener): void {
    const index: number = CoverEvents.listeners.indexOf(listener);
    if (index >= 0) {
      CoverEvents.listeners.splice(index, 1);
    }
  }

  static notify(trackId: string): void {
    const snapshot: CoverChangeListener[] = CoverEvents.listeners.slice(0);
    for (const listener of snapshot) {
      try {
        listener(trackId);
      } catch (_error) {
        // 单个页面刷新失败不应影响其他页面。
      }
    }
  }
}
