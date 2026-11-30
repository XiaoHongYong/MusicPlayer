import { router } from '@kit.ArkUI';
import { QueuePanel } from '../components/QueuePanel';
import { AppIcon } from '../components/Icons';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';
import { PlayerService } from '../service/PlayerService';

@Entry
@Component
struct QueuePage {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;

  build() {
    Column() {
      Row() {
        AppIcon({
          source: $r('app.media.ic_chevron_left'),
          iconSize: 26,
          color: $r('app.color.text_primary'),
          label: '返回',
          hitSize: 44,
          onTap: () => router.back()
        })
        Text('播放队列')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text('清空')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 10, right: 4 })
          .onClick(() => PlayerService.get().clearQueue())
      }
      .width('100%')
      .padding({ left: 8, right: 14, top: 10, bottom: 8 })

      QueuePanel({
        accentColor: this.accentColor,
        dark: false,
        showHeader: false
      })
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}
