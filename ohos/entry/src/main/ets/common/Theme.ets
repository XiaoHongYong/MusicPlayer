export const ACCENT_STORAGE_KEY: string = 'ui.accent';
export const DEFAULT_ACCENT: string = '#FF5A7BFF';

/** 设置页可选强调色（含默认蓝）。 */
export const ACCENT_PRESETS: string[] = [
  '#FF5A7BFF',
  '#FFFF6B6B',
  '#FF34C759',
  '#FFFF9F0A',
  '#FFBF5AF2',
  '#FF64D2FF'
];

/**
 * 运行时主题：强调色走 AppStorage，供各页 @StorageLink / @StorageProp 绑定。
 * 资源色 `app.color.accent` 仍作兜底默认值。
 */
export class Theme {
  static seed(color: string): void {
    AppStorage.setOrCreate(ACCENT_STORAGE_KEY, Theme.normalize(color));
  }

  static applyAccent(color: string): void {
    AppStorage.setOrCreate(ACCENT_STORAGE_KEY, Theme.normalize(color));
  }

  static currentAccent(): string {
    const value: string | undefined = AppStorage.get<string>(ACCENT_STORAGE_KEY);
    if (value === undefined || value.length === 0) {
      return DEFAULT_ACCENT;
    }
    return value;
  }

  static normalize(color: string): string {
    const raw: string = color.trim().toUpperCase();
    if (/^#[0-9A-F]{8}$/.test(raw)) {
      return raw;
    }
    if (/^#[0-9A-F]{6}$/.test(raw)) {
      return `#FF${raw.substring(1)}`;
    }
    return DEFAULT_ACCENT;
  }
}
