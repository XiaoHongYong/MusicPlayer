import { SystemBars } from '../common/SystemBars';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { AppIcon } from '../components/Icons';
import { ServerCandidateView, SyncService } from '../sync/SyncService';
import { Logger } from '../common/Logger';
import { router } from '@kit.ArkUI';

const TAG = 'JoinPage';

/**
 * 加入局域网同步：发现 → 输入验证码 → 等待批准。
 * 配对成功后自动开始同步，并跳到同步中心。
 */
@Entry
@Component
struct JoinPage {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @State menuOpen: boolean = false;
  @State statusText: string = '';
  @State candidates: ServerCandidateView[] = [];
  @State selectedServerId: string = '';
  @State passcode: string = '';
  @State pairingBusy: boolean = false;
  @State discovering: boolean = false;
  @State progressLabel: string = '';
  private readonly menuPage: SideMenuPage = 'join';
  private sync = SyncService.get();
  private unsub?: () => void;

  aboutToAppear(): void {
    SystemBars.applyTheme();
    this.sync.ensureReady();
    this.refreshStatus();
    this.unsub = this.sync.subscribe(() => {
      this.progressLabel = this.sync.progressLabel;
      this.candidates = this.sync.candidates;
      if (this.sync.pairedServerId.length > 0 && !this.pairingBusy) {
        this.statusText = `已配对 ${this.sync.pairedServerName || this.sync.pairedServerId}`;
      }
    });
    if (this.sync.pairedServerId.length > 0) {
      this.statusText = `已配对「${this.sync.pairedServerName || this.sync.pairedServerId}」，可返回同步页。`;
    } else {
      void this.onDiscover();
    }
  }

  aboutToDisappear(): void {
    if (this.unsub) {
      this.unsub();
      this.unsub = undefined;
    }
  }

  onPageShow(): void {
    SystemBars.applyTheme();
  }

  private refreshStatus(): void {
    this.candidates = this.sync.candidates;
    this.progressLabel = this.sync.progressLabel;
    if (this.sync.pairedServerId.length > 0) {
      this.statusText = `已配对「${this.sync.pairedServerName || this.sync.pairedServerId}」`;
    } else if (this.sync.lastError.length > 0) {
      this.statusText = this.sync.lastError;
    } else {
      this.statusText = this.sync.isNativeReady()
        ? '① 发现电脑  ② 输入 6 位验证码  ③ 在电脑上批准'
        : (this.sync.lastError || 'LAN Sync 原生模块未加载');
    }
  }

  private async onDiscover(): Promise<void> {
    this.discovering = true;
    this.statusText = '正在发现局域网电脑…';
    // 鸿蒙 mdnsmanager 偏被动收宣告；桌面周期宣告间隔约 1.5s，给足窗口。
    const list = await this.sync.discover(8000);
    this.candidates = list;
    this.discovering = false;
    if (list.length > 0 && this.selectedServerId.length === 0) {
      this.selectedServerId = list[0].server_id;
    }
    this.refreshStatus();
    if (list.length === 0 && this.sync.lastError.length === 0) {
      this.statusText = '未发现服务器。请确认电脑已开启同步，并与手机在同一局域网后点「重新发现」。';
    } else if (list.length > 0) {
      this.statusText = `发现 ${list.length} 台。已选「${this.selectedName()}」，请输入验证码。`;
    }
  }

  private selectedName(): string {
    for (let i = 0; i < this.candidates.length; i++) {
      if (this.candidates[i].server_id === this.selectedServerId) {
        return this.candidates[i].instance_name;
      }
    }
    return this.selectedServerId;
  }

  private async onPair(): Promise<void> {
    if (this.pairingBusy) {
      return;
    }
    const sid = this.selectedServerId;
    const code = this.passcode.trim();
    Logger.info(TAG, `onPair click sidLen=${sid.length} codeLen=${code.length}`);
    if (sid.length === 0) {
      this.statusText = '请先点选列表中的电脑。';
      return;
    }
    if (code.length < 6) {
      this.statusText = '请输入电脑上显示的 6 位验证码。';
      return;
    }
    this.pairingBusy = true;
    this.statusText = '配对中…请到电脑网页点「批准设备」。';
    const ok = await this.sync.pair(sid, code);
    this.pairingBusy = false;
    this.refreshStatus();
    if (ok) {
      this.statusText = '配对成功，正在后台同步…';
      setTimeout(() => {
        router.replaceUrl({ url: 'pages/SyncPage' });
      }, 400);
    } else {
      this.statusText = this.sync.lastError || '配对失败';
    }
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
          Text('加入电脑')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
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
          Column({ space: 14 }) {
            Column({ space: 8 }) {
              Text('三步加入')
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
              Text(this.statusText)
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
                .lineHeight(22)
                .width('100%')
              if (this.pairingBusy || this.discovering) {
                Row({ space: 8 }) {
                  LoadingProgress()
                    .width(16)
                    .height(16)
                    .color(this.accentColor)
                  Text(this.progressLabel || (this.pairingBusy ? '等待电脑批准…' : '搜索中…'))
                    .fontSize(13)
                    .fontColor($r('app.color.text_secondary'))
                }
                .width('100%')
                .margin({ top: 4 })
              }
            }
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))

            Button(this.discovering ? '正在发现…' : '重新发现')
              .width('100%')
              .enabled(!this.discovering && !this.pairingBusy)
              .onClick(() => {
                void this.onDiscover();
              })

            if (this.candidates.length > 0) {
              Column({ space: 0 }) {
                ForEach(this.candidates, (c: ServerCandidateView) => {
                  Row() {
                    Column({ space: 2 }) {
                      Text(c.instance_name)
                        .fontSize(15)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.text_primary'))
                      Text(`${c.addresses[0] ?? ''}:${c.port}`)
                        .fontSize(12)
                        .fontColor($r('app.color.text_secondary'))
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    if (this.selectedServerId === c.server_id) {
                      Text('已选')
                        .fontSize(12)
                        .fontColor(this.accentColor)
                    }
                  }
                  .width('100%')
                  .padding(14)
                  .backgroundColor(this.selectedServerId === c.server_id ? '#1A5A7BFF' : Color.Transparent)
                  .onClick(() => {
                    this.selectedServerId = c.server_id;
                  })
                }, (c: ServerCandidateView) => c.server_id)
              }
              .width('100%')
              .borderRadius(16)
              .backgroundColor($r('app.color.card_background'))
              .clip(true)
            }

            Column({ space: 8 }) {
              Text('电脑上的 6 位验证码')
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
              TextInput({ placeholder: '123456', text: this.passcode })
                .type(InputType.Number)
                .maxLength(6)
                .onChange((v: string) => {
                  this.passcode = v.replace(/\D/g, '').substring(0, 6);
                })
              Button(this.pairingBusy ? '配对中…' : '加入 / 配对')
                .width('100%')
                .enabled(!this.pairingBusy && this.selectedServerId.length > 0 && this.passcode.length >= 6)
                .onClick(() => {
                  void this.onPair();
                })
            }
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))

            Button('返回同步中心')
              .width('100%')
              .backgroundColor(Color.Transparent)
              .fontColor($r('app.color.text_secondary'))
              .onClick(() => {
                router.replaceUrl({ url: 'pages/SyncPage' });
              })
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 8, bottom: 40 })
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
