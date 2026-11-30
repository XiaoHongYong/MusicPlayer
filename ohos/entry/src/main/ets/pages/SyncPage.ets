import { SystemBars } from '../common/SystemBars';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { AppIcon } from '../components/Icons';
import { SyncProgressStep, SyncService } from '../sync/SyncService';
import { router } from '@kit.ArkUI';

/**
 * 同步中心：连接状态、进度、结果；未配对时引导加入。
 * 同步任务挂在 SyncService 单例上，离开本页也会继续。
 */
@Entry
@Component
struct SyncPage {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @State menuOpen: boolean = false;
  @State headline: string = '';
  @State detail: string = '';
  @State progressLabel: string = '';
  @State progressStep: SyncProgressStep = 'idle';
  @State paired: boolean = false;
  @State serverName: string = '';
  @State syncing: boolean = false;
  @State autoSync: boolean = true;
  @State lastError: string = '';
  @State lastSyncAt: number = 0;
  @State tick: number = 0;
  private readonly menuPage: SideMenuPage = 'sync';
  private sync = SyncService.get();
  private unsub?: () => void;
  private pollTimer: number = -1;

  aboutToAppear(): void {
    SystemBars.applyTheme();
    this.sync.ensureReady();
    this.refreshFromService();
    this.unsub = this.sync.subscribe(() => {
      this.refreshFromService();
    });
    this.pollTimer = setInterval(() => {
      this.tick += 1;
      if (this.sync.syncInFlight) {
        this.refreshFromService();
      }
    }, 800);
  }

  aboutToDisappear(): void {
    if (this.unsub) {
      this.unsub();
      this.unsub = undefined;
    }
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  onPageShow(): void {
    SystemBars.applyTheme();
    this.refreshFromService();
  }

  private refreshFromService(): void {
    this.paired = this.sync.pairedServerId.length > 0;
    this.serverName = this.sync.pairedServerName || this.sync.pairedServerId;
    this.headline = this.sync.statusHeadline();
    this.detail = this.sync.resultDetail();
    this.progressLabel = this.sync.progressLabel;
    this.progressStep = this.sync.progressStep;
    this.syncing = this.sync.syncInFlight;
    this.autoSync = this.sync.autoSyncEnabled;
    this.lastError = this.sync.lastError;
    this.lastSyncAt = this.sync.lastSyncAt;
  }

  private stepState(id: SyncProgressStep): 'done' | 'active' | 'todo' {
    const order: SyncProgressStep[] = ['prepare', 'connecting', 'syncing', 'done'];
    if (this.progressStep === 'idle') {
      return 'todo';
    }
    if (this.progressStep === 'error') {
      return id === 'prepare' || id === 'connecting' ? 'active' : 'todo';
    }
    if (this.progressStep === 'done') {
      return 'done';
    }
    const cur = order.indexOf(this.progressStep);
    const idx = order.indexOf(id);
    if (idx < 0) {
      return 'todo';
    }
    if (idx < cur) {
      return 'done';
    }
    if (idx === cur) {
      return 'active';
    }
    return 'todo';
  }

  private async onSyncNow(): Promise<void> {
    if (!this.paired) {
      return;
    }
    await this.sync.connectAndSync();
    this.refreshFromService();
  }

  private confirmUnpair(): void {
    AlertDialog.show({
      title: '解除配对',
      message: '确定解除与此服务器的配对？解除后需重新加入才能同步。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '解除配对',
        fontColor: '#FF4D4F',
        action: () => {
          void this.onUnpair();
        }
      }
    });
  }

  private async onUnpair(): Promise<void> {
    await this.sync.unpair();
    this.refreshFromService();
  }

  @Builder
  stepRow(id: SyncProgressStep, label: string) {
    Row({ space: 10 }) {
      if (this.stepState(id) === 'done') {
        Text('✓')
          .fontSize(14)
          .fontColor(this.accentColor)
          .width(18)
      } else if (this.stepState(id) === 'active') {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(this.accentColor)
      } else {
        Text('○')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .width(18)
      }
      Text(label)
        .fontSize(14)
        .fontColor(this.stepState(id) === 'todo' ? $r('app.color.text_secondary') : $r('app.color.text_primary'))
    }
    .width('100%')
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
          if (this.syncing) {
            Row({ space: 6 }) {
              LoadingProgress()
                .width(14)
                .height(14)
                .color(this.accentColor)
              Text('同步中')
                .fontSize(12)
                .fontColor(this.accentColor)
            }
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(999)
            .backgroundColor('#1A5A7BFF')
            .margin({ right: 4 })
          }
          AppIcon({
            source: $r('app.media.ic_close'),
            iconSize: 22,
            color: $r('app.color.text_secondary'),
            label: '关闭',
            hitSize: 44,
            onTap: () => {
              router.back();
            }
          })
        }
        .width('100%')
        .padding({ left: 8, right: 8, top: 10, bottom: 8 })

        Scroll() {
          Column({ space: 16 }) {
            // 状态卡
            Column({ space: 8 }) {
              Text(this.paired ? '已连接' : '未加入')
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
              Text(this.paired ? (this.serverName || '电脑') : '局域网同步')
                .fontSize(22)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
                .width('100%')
              Text(this.headline)
                .fontSize(14)
                .fontColor($r('app.color.text_secondary'))
                .lineHeight(20)
                .width('100%')
              if (this.paired && this.lastSyncAt > 0) {
                Text(this.detail)
                  .fontSize(13)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                  .margin({ top: 4 })
              }
            }
            .width('100%')
            .padding(18)
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))

            if (this.paired) {
              Column({ space: 12 }) {
                Text('同步进度')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                this.stepRow('prepare', '准备连接')
                this.stepRow('connecting', '建立会话')
                this.stepRow('syncing', '同步音乐库')
                this.stepRow('done', '完成')
                if (this.progressLabel.length > 0) {
                  Text(this.progressLabel)
                    .fontSize(13)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                    .margin({ top: 4 })
                }
                if (this.lastError.length > 0 && this.progressStep === 'error') {
                  Text(this.lastError)
                    .fontSize(13)
                    .fontColor('#C62828')
                    .width('100%')
                }
              }
              .width('100%')
              .padding(18)
              .borderRadius(16)
              .backgroundColor($r('app.color.card_background'))

              Column({ space: 10 }) {
                Button(this.syncing ? '同步进行中…' : '立即同步')
                  .width('100%')
                  .enabled(!this.syncing)
                  .onClick(() => {
                    void this.onSyncNow();
                  })
                Row() {
                  Text('后台自动同步')
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.autoSync })
                    .selectedColor(this.accentColor)
                    .onChange((on: boolean) => {
                      this.sync.setAutoSyncEnabled(on);
                      this.autoSync = on;
                    })
                }
                .width('100%')
                .padding({ top: 4, bottom: 4 })

                Text('同步会拉取全部曲库与音频。未完成或失败的文件，会在自动同步或点「立即同步」时继续下载。')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
                  .width('100%')

                Button('解除配对')
                  .width('100%')
                  .backgroundColor(Color.Transparent)
                  .fontColor($r('app.color.text_secondary'))
                  .onClick(() => {
                    this.confirmUnpair();
                  })
              }
              .width('100%')
            } else {
              Column({ space: 12 }) {
                Text('加入电脑后即可同步音乐库、歌单与播放记录。')
                  .fontSize(14)
                  .fontColor($r('app.color.text_secondary'))
                  .lineHeight(20)
                  .width('100%')
                if (this.lastError.length > 0) {
                  Text(this.lastError)
                    .fontSize(13)
                    .fontColor('#C62828')
                    .width('100%')
                }
                Button('去发现并加入')
                  .width('100%')
                  .onClick(() => {
                    router.pushUrl({ url: 'pages/JoinPage' });
                  })
              }
              .width('100%')
              .padding(18)
              .borderRadius(16)
              .backgroundColor($r('app.color.card_background'))
            }
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 12, bottom: 40 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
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
