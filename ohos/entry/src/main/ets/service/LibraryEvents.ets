import { LibraryChangeListener } from '../model/PlayerTypes';

/**
 * 曲库变更通知。导入、收藏、歌单改动后让各页面重新查询数据库。
 */
export class LibraryEvents {
  private static listeners: LibraryChangeListener[] = [];

  static subscribe(listener: LibraryChangeListener): void {
    if (LibraryEvents.listeners.indexOf(listener) < 0) {
      LibraryEvents.listeners.push(listener);
    }
  }

  static unsubscribe(listener: LibraryChangeListener): void {
    const index: number = LibraryEvents.listeners.indexOf(listener);
    if (index >= 0) {
      LibraryEvents.listeners.splice(index, 1);
    }
  }

  static notify(): void {
    const snapshot: LibraryChangeListener[] = LibraryEvents.listeners.slice(0);
    for (const listener of snapshot) {
      try {
        listener();
      } catch (error) {
        // 单个页面刷新失败不应影响其他页面。
      }
    }
  }
}
