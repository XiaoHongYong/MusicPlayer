import { router } from '@kit.ArkUI';
import { HOME_TAB_QUEUE, NavigationState } from '../common/NavigationState';

/**
 * 兼容旧入口：播放队列已并入首页主 Tab，进入本页立即切到对应 Tab。
 */
@Entry
@Component
struct QueuePage {
  aboutToAppear(): void {
    NavigationState.openHomeTab(HOME_TAB_QUEUE);
    router.replaceUrl({ url: 'pages/Index' });
  }

  build() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.page_background'))
  }
}
