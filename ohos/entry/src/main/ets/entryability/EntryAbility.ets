import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { AppContext } from '../common/AppContext';
import { AppSettings } from '../common/AppSettings';
import { HOME_TAB_KEY, HOME_TAB_LIBRARY } from '../common/NavigationState';
import { DEFAULT_ACCENT, Theme } from '../common/Theme';
import { MusicDatabase } from '../db/MusicDatabase';
import { PlayerService } from '../service/PlayerService';
import { SyncService } from '../sync/SyncService';

const DOMAIN = 0x0000;
const TAG = 'MusicPlayer';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onCreate');
    AppContext.set(this.context);
    Theme.seed(DEFAULT_ACCENT);
    AppStorage.setOrCreate(HOME_TAB_KEY, HOME_TAB_LIBRARY);
    this.bootstrap();
  }

  private async bootstrap(): Promise<void> {
    try {
      await MusicDatabase.ready(this.context);
      Theme.seed(await AppSettings.accentColor());
      await PlayerService.get().init(this.context);
      // 已配对则后台自动同步（不阻塞首屏）
      void SyncService.get().bootstrapAutoSync();
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'bootstrap failed: %{public}s', JSON.stringify(error));
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onDestroy');
    PlayerService.get().release().catch(() => {});
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/NowPlaying', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'Failed to load content: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'Content loaded');
    });
  }

  onWindowStageDestroy(): void {
  }

  onForeground(): void {
    void SyncService.get().onForeground();
    void PlayerService.get().onAppForegroundChanged(true);
  }

  onBackground(): void {
    void PlayerService.get().onAppForegroundChanged(false);
    PlayerService.get().saveCurrentState();
  }
}
