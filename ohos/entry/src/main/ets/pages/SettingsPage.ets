import { SystemBars } from '../common/SystemBars';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { AppIcon } from '../components/Icons';

@Entry
@Component
struct SettingsPage {
  @State menuOpen: boolean = false;
  private readonly menuPage: SideMenuPage = 'settings';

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
          Text('设置')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 8, right: 16, top: 10, bottom: 8 })

        Column({ space: 10 }) {
          Text('应用设置')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Text('主题、歌词、动态效果和同步相关选项将在后续版本加入。当前主题跟随系统深浅色。')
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
