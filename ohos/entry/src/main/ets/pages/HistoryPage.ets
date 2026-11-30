import { router } from '@kit.ArkUI';
import { HOME_TAB_HISTORY, NavigationState } from '../common/NavigationState';

/**
 * 兼容旧入口：播放历史已并入首页主 Tab，进入本页立即切到对应 Tab。
 */
@Entry
@Component
struct HistoryPage {
  aboutToAppear(): void {
    NavigationState.openHomeTab(HOME_TAB_HISTORY);
    router.replaceUrl({ url: 'pages/Index' });
  }

  build() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.page_background'))
  }
}
