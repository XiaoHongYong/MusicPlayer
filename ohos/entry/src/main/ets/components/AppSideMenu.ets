import { router } from '@kit.ArkUI';
import { AppIcon } from './Icons';

/** 侧栏当前所在页面，用于高亮与避免重复跳转。 */
export type SideMenuPage = 'library' | 'nowPlaying' | 'sync' | 'settings';

/**
 * 统一系统侧滑菜单：媒体库、正在播放、同步、设置。
 * 由各主页面左上角菜单按钮打开。
 */
@Component
export struct AppSideMenu {
  @Watch('onOpenChanged')
  @Link open: boolean;
  @Prop current: SideMenuPage = 'library';
  @State private shown: boolean = false;
  private hideTimer: number = -1;

  aboutToAppear(): void {
    if (this.open) {
      this.shown = true;
    }
  }

  aboutToDisappear(): void {
    this.clearHideTimer();
  }

  onOpenChanged(): void {
    if (this.open) {
      this.clearHideTimer();
      this.shown = true;
      return;
    }
    this.clearHideTimer();
    this.hideTimer = setTimeout(() => {
      this.shown = false;
      this.hideTimer = -1;
    }, 220);
  }

  private clearHideTimer(): void {
    if (this.hideTimer >= 0) {
      clearTimeout(this.hideTimer);
      this.hideTimer = -1;
    }
  }

  private dismiss(): void {
    if (this.open) {
      this.open = false;
    }
  }

  private onSelect(page: SideMenuPage): void {
    if (page === this.current) {
      this.dismiss();
      return;
    }
    this.dismiss();
    setTimeout(() => {
      this.navigateTo(page);
    }, 40);
  }

  private navigateTo(page: SideMenuPage): void {
    if (page === 'library') {
      router.back({ url: 'pages/Index' });
      return;
    }
    if (page === 'nowPlaying') {
      if (this.current === 'library') {
        router.pushUrl({ url: 'pages/NowPlaying' });
      } else {
        // 从同步/设置切入播放页：替换当前页，避免重复堆栈。
        router.replaceUrl({ url: 'pages/NowPlaying' });
      }
      return;
    }
    if (page === 'sync') {
      if (this.current === 'settings') {
        router.replaceUrl({ url: 'pages/SyncPage' });
      } else {
        router.pushUrl({ url: 'pages/SyncPage' });
      }
      return;
    }
    if (page === 'settings') {
      if (this.current === 'sync') {
        router.replaceUrl({ url: 'pages/SettingsPage' });
      } else {
        router.pushUrl({ url: 'pages/SettingsPage' });
      }
    }
  }

  build() {
    if (this.shown) {
      Stack({ alignContent: Alignment.Start }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#66000000')
          .opacity(this.open ? 1 : 0)
          .animation({ duration: 200, curve: Curve.EaseOut })
          .onClick(() => this.dismiss())

        Column() {
          Column({ space: 3 }) {
            this.menuRow('library', '媒体库', $r('app.media.ic_library_music'))
            this.menuRow('nowPlaying', '正在播放', $r('app.media.ic_queue_music'))
            this.menuRow('sync', '同步', $r('app.media.ic_refresh'))
            this.menuRow('settings', '设置', $r('app.media.ic_settings'))
          }
          .width('100%')
          .padding({ left: 9, right: 9, top: 56 })

          Blank()
        }
        .width('58%')
        .constraintSize({ maxWidth: 240 })
        .height('100%')
        .backgroundColor($r('app.color.card_background'))
        .shadow({ radius: 18, color: '#40000000', offsetX: 3 })
        .translate({ x: this.open ? 0 : -18 })
        .opacity(this.open ? 1 : 0)
        .animation({ duration: 220, curve: Curve.EaseOut })
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(this.open ? HitTestMode.Default : HitTestMode.None)
    } else {
      Column()
        .width(0)
        .height(0)
    }
  }

  @Builder
  menuRow(page: SideMenuPage, title: string, icon: Resource) {
    Row({ space: 12 }) {
      AppIcon({
        source: icon,
        iconSize: 22,
        color: page === this.current ? $r('app.color.accent') : $r('app.color.text_primary'),
        label: title,
        hitSize: 22
      })
      Text(title)
        .fontSize(20)
        .fontWeight(page === this.current ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(page === this.current ? $r('app.color.accent') : $r('app.color.text_primary'))
        .layoutWeight(1)
    }
    .width('100%')
    .height(48)
    .padding({ left: 10, right: 10 })
    .borderRadius(9)
    .backgroundColor(page === this.current ? '#1A5A7BFF' : Color.Transparent)
    .onClick(() => this.onSelect(page))
    .accessibilityText(title)
  }
}
