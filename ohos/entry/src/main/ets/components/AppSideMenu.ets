import { promptAction, router } from '@kit.ArkUI';
import {
  HOME_TAB_HISTORY,
  HOME_TAB_LIBRARY,
  HOME_TAB_QUEUE,
  NavigationState
} from '../common/NavigationState';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';
import { ImportResult, ImportService } from '../service/ImportService';
import { LibraryEvents } from '../service/LibraryEvents';
import { AppIcon } from './Icons';

/** 侧栏当前所在页面，用于高亮与避免重复跳转。 */
export type SideMenuPage =
  'library' | 'queue' | 'history' | 'nowPlaying' | 'join' | 'sync' | 'settings';

/**
 * 统一系统侧滑菜单：音乐库、播放队列、播放历史、正在播放、同步、导入、设置。
 * 库/队列/历史共用 pages/Index 底部主 Tab。
 */
@Component
export struct AppSideMenu {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @Watch('onOpenChanged')
  @Link open: boolean;
  @Prop current: SideMenuPage = 'library';
  @State private shown: boolean = false;
  @State private importing: boolean = false;
  @State private importMessage: string = '';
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
    }
    this.hideTimer = -1;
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

  private onImport(): void {
    this.dismiss();
    setTimeout(() => {
      void this.importMusic();
    }, 40);
  }

  private async importMusic(): Promise<void> {
    if (this.importing) {
      return;
    }
    this.importing = true;
    this.importMessage = '准备导入…';
    try {
      const result: ImportResult = await ImportService.importFromPicker(
        (done: number, total: number, _name: string) => {
          this.importMessage = total > 0 ? `正在导入 ${Math.min(done + 1, total)}/${total}` : '正在导入…';
        });
      promptAction.showToast({
        message: `导入 ${result.imported} 首，跳过重复 ${result.duplicated} 首，失败 ${result.failed} 首`
      });
      LibraryEvents.notify();
    } finally {
      this.importing = false;
      this.importMessage = '';
    }
  }

  private isHomePage(page: SideMenuPage): boolean {
    return page === 'library' || page === 'queue' || page === 'history';
  }

  private homeTabFor(page: SideMenuPage): number {
    if (page === 'queue') {
      return HOME_TAB_QUEUE;
    }
    if (page === 'history') {
      return HOME_TAB_HISTORY;
    }
    return HOME_TAB_LIBRARY;
  }

  private navigateTo(page: SideMenuPage): void {
    if (this.isHomePage(page)) {
      NavigationState.openHomeTab(this.homeTabFor(page));
      if (this.isHomePage(this.current)) {
        // 已在首页：只切 Tab，不重复 push。
        return;
      }
      if (this.current === 'nowPlaying') {
        router.pushUrl({ url: 'pages/Index' });
      } else {
        router.replaceUrl({ url: 'pages/Index' });
      }
      return;
    }

    if (page === 'nowPlaying') {
      if (this.isHomePage(this.current)) {
        router.back();
      } else {
        router.replaceUrl({ url: 'pages/NowPlaying' });
      }
      return;
    }

    const url =
      page === 'join' ? 'pages/JoinPage' :
        page === 'sync' ? 'pages/SyncPage' :
          'pages/SettingsPage';
    if (this.isHomePage(this.current) || this.current === 'nowPlaying') {
      router.pushUrl({ url });
    } else {
      router.replaceUrl({ url });
    }
  }

  build() {
    Stack() {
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
              this.menuRow('library', '音乐库', $r('app.media.ic_library_music'))
              this.menuRow('queue', '播放队列', $r('app.media.ic_queue_music'))
              this.menuRow('history', '播放历史', $r('app.media.ic_order'))
              this.menuRow('nowPlaying', '正在播放', $r('app.media.ic_play'))
              this.menuRow('sync', '同步', $r('app.media.ic_refresh'))
              this.actionRow('导入', $r('app.media.ic_file_upload'), () => this.onImport())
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
      }

      if (this.importing) {
        Column({ space: 12 }) {
          LoadingProgress()
            .width(48)
            .height(48)
            .color('#FFFFFFFF')
          Text(this.importMessage)
            .fontSize(14)
            .fontColor('#FFFFFFFF')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#99000000')
      }
    }
    .width(this.shown || this.importing ? '100%' : 0)
    .height(this.shown || this.importing ? '100%' : 0)
  }

  @Builder
  menuRow(page: SideMenuPage, title: string, icon: Resource) {
    Row({ space: 12 }) {
      AppIcon({
        source: icon,
        iconSize: 22,
        color: page === this.current ? this.accentColor : $r('app.color.text_primary'),
        label: title,
        hitSize: 22
      })
      Text(title)
        .fontSize(20)
        .fontWeight(page === this.current ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(page === this.current ? this.accentColor : $r('app.color.text_primary'))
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

  @Builder
  actionRow(title: string, icon: Resource, onTap: () => void) {
    Row({ space: 12 }) {
      AppIcon({
        source: icon,
        iconSize: 22,
        color: $r('app.color.text_primary'),
        label: title,
        hitSize: 22
      })
      Text(title)
        .fontSize(20)
        .fontWeight(FontWeight.Regular)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
    }
    .width('100%')
    .height(48)
    .padding({ left: 10, right: 10 })
    .borderRadius(9)
    .backgroundColor(Color.Transparent)
    .enabled(!this.importing)
    .opacity(this.importing ? 0.45 : 1)
    .onClick(() => onTap())
    .accessibilityText(title)
  }
}
