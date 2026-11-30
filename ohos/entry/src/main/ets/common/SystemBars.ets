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

  /** 播放页：底部导航栏透明，让播控区域延伸到屏幕最底部。 */
  static async applyNowPlaying(): Promise<void> {
    await SystemBars.applyBars('#FF07080C', '#FFFFFFFF', '#00000000', '#FFFFFFFF', '#FF07080C');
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
