import { SystemBars } from '../common/SystemBars';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { AppIcon } from '../components/Icons';

@Entry
@Component
struct SyncPage {
  @State menuOpen: boolean = false;
  private readonly menuPage: SideMenuPage = 'sync';

  aboutToAppear(): void {
    SystemBars.applyTheme();
  }

  onPageShow(): void {
    SystemBars.applyTheme();
  }

  build() {
    Stack() {
      Column() {
        Row() {
          AppIcon({
            source: $r('app.media.ic_menu'),
            iconSize: 26,
            color: $r('app.color.text_primary'),
            label: '打开菜单',
            hitSize: 44,
            onTap: () => {
              this.menuOpen = true;
            }
          })
          Text('同步')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 8, right: 16, top: 10, bottom: 8 })

        Column({ space: 10 }) {
          Text('与电脑版同步媒体库')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Text('电脑端媒体库同步将在后续版本提供。当前可先通过媒体库页的「导入」添加本地音乐。')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .lineHeight(22)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding({ left: 28, right: 28 })
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.page_background'))

      AppSideMenu({
        open: $menuOpen,
        current: this.menuPage
      })
    }
    .width('100%')
    .height('100%')
  }
}
