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
    await SystemBars.apply(
      dark ? '#FF0E0F13' : '#FFF6F6F9',
      dark ? '#FFF2F3F5' : '#FF17181C'
    );
  }

  static async applyNowPlaying(): Promise<void> {
    await SystemBars.apply('#FF07080C', '#FFFFFFFF');
  }

  private static async apply(background: string, content: string): Promise<void> {
    SystemBars.requestId++;
    const id: number = SystemBars.requestId;
    try {
      const win: window.Window = await window.getLastWindow(AppContext.get());
      // 页面快速切换时，只让最后一次请求生效。
      if (id !== SystemBars.requestId) {
        return;
      }
      win.setWindowBackgroundColor(background);
      await win.setWindowSystemBarProperties({
        statusBarColor: background,
        statusBarContentColor: content,
        navigationBarColor: background,
        navigationBarContentColor: content
      });
    } catch (error) {
      Logger.warn(TAG, `apply system bars failed: ${JSON.stringify(error)}`);
    }
  }
}
