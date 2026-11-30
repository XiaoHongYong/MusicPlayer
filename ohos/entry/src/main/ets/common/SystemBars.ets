import { ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { AppContext } from './AppContext';
import { Logger } from './Logger';

const TAG = 'SystemBars';

/**
 * 让状态栏、导航栏和窗口底色跟随页面，避免底部露出系统默认的浅色条。
 */
export class SystemBars {
  private static requestId: number = 0;

  static isDarkMode(): boolean {
    return AppContext.get().config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  static async applyTheme(): Promise<void> {
    const dark: boolean = SystemBars.isDarkMode();
    const page: string = dark ? '#FF0E0F13' : '#FFF6F6F9';
    const content: string = dark ? '#FFF2F3F5' : '#FF17181C';
    await SystemBars.applyBars(page, content, page, content, page);
  }

  /** 曲库页：有迷你播控时让底部导航栏透明，露出应用自己的播控背景。 */
  static async applyLibrary(hasMiniPlayer: boolean): Promise<void> {
    const dark: boolean = SystemBars.isDarkMode();
    const page: string = dark ? '#FF0E0F13' : '#FFF6F6F9';
    const content: string = dark ? '#FFF2F3F5' : '#FF17181C';
    const nav: string = hasMiniPlayer ? '#00000000' : page;
    const navContent: string = hasMiniPlayer ? '#FFFFFFFF' : content;
    const windowBg: string = hasMiniPlayer ? '#FF12141A' : page;
    await SystemBars.applyBars(page, content, nav, navContent, windowBg);
  }

  /**
   * 播放页：状态栏/窗口底色跟随封面氛围色；底部导航透明，播控可铺到屏幕底。
   * @param topColor 状态栏与顶部 SafeArea 色（#RRGGBB）
   * @param bottomColor 窗口底与底部 SafeArea 色（#RRGGBB）
   */
  static async applyNowPlaying(topColor: string = '#07080C', bottomColor: string = '#07080C'): Promise<void> {
    const top: string = SystemBars.toArgb(topColor);
    const bottom: string = SystemBars.toArgb(bottomColor);
    await SystemBars.applyBars(top, '#FFFFFFFF', '#00000000', '#FFFFFFFF', bottom);
  }

  /** `#RRGGBB` / `#AARRGGBB` → 系统栏用的 `#AARRGGBB`。 */
  private static toArgb(hex: string): string {
    const raw: string = hex.startsWith('#') ? hex.substring(1) : hex;
    if (raw.length === 8) {
      return `#${raw.toUpperCase()}`;
    }
    if (raw.length === 6) {
      return `#FF${raw.toUpperCase()}`;
    }
    return '#FF07080C';
  }

  private static async applyBars(statusBg: string, statusContent: string, navBg: string,
    navContent: string, windowBg: string): Promise<void> {
    SystemBars.requestId++;
    const id: number = SystemBars.requestId;
    try {
      const win: window.Window = await window.getLastWindow(AppContext.get());
      if (id !== SystemBars.requestId) {
        return;
      }
      win.setWindowBackgroundColor(windowBg);
      await win.setWindowSystemBarProperties({
        statusBarColor: statusBg,
        statusBarContentColor: statusContent,
        navigationBarColor: navBg,
        navigationBarContentColor: navContent
      });
    } catch (error) {
      Logger.warn(TAG, `apply system bars failed: ${JSON.stringify(error)}`);
    }
  }
}
