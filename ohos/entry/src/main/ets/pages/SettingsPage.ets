import { promptAction, router } from '@kit.ArkUI';
import { SystemBars } from '../common/SystemBars';
import { Format } from '../common/Format';
import {
  AlbumArtSourceMode,
  AppSettings,
  LyricBilingualMode,
  LyricFocusSizeMode
} from '../common/AppSettings';
import { ACCENT_PRESETS, ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { AppIcon } from '../components/Icons';
import { PlayerService } from '../service/PlayerService';
import { CleanupResult, LibraryStorageStats, StorageService } from '../service/StorageService';
import { LibraryEvents } from '../service/LibraryEvents';
import { SyncService } from '../sync/SyncService';
import { Logger } from '../common/Logger';

const SETTINGS_TAG = 'SettingsPage';

/**
 * 本地存储行。必须用 @Prop 接收数值：@Builder 按值传参时父组件 @State 更新不会刷新子树，
 * 会一直停在初始占位「—」。
 */
@Component
struct StorageStatRow {
  title: string = '';
  @Prop value: string = '—';

  build() {
    Row() {
      Text(this.title)
        .fontSize(15)
        .fontColor($r('app.color.text_primary'))
      Blank().layoutWeight(1)
      Text(this.value)
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 12 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }
}

@Entry
@Component
struct SettingsPage {
  @StorageLink(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @State menuOpen: boolean = false;
  @State autoSync: boolean = true;
  @State bilingualMode: string = 'stack';
  @State lyricFocusSizeMode: string = 'enlarge';
  @State lyricFontSize: number = 22;
  @State desktopLyric: boolean = false;
  @State desktopLyricSupported: boolean = false;
  @State albumArtAuto: boolean = true;
  @State albumArtSource: string = 'auto';
  @State pairedName: string = '';
  @State storageBusy: boolean = false;
  @State storageAudio: string = '—';
  @State storageCover: string = '—';
  @State storageLyric: string = '—';
  @State storageFree: string = '—';
  @State storageUsed: string = '—';
  @State storageTotal: string = '—';
  @State storageLocal: string = '—';
  @State storagePending: string = '—';
  @State storageMissing: string = '—';
  private readonly menuPage: SideMenuPage = 'settings';
  private sync = SyncService.get();

  aboutToAppear(): void {
    SystemBars.applyTheme();
    this.refreshFromServices();
    void this.loadPrefs();
    void this.reloadStorage();
  }

  onPageShow(): void {
    SystemBars.applyTheme();
    this.refreshFromServices();
    void this.reloadStorage();
  }

  private refreshFromServices(): void {
    this.autoSync = this.sync.autoSyncEnabled;
    this.pairedName = this.sync.pairedServerName || this.sync.pairedServerId;
  }

  private async reloadStorage(): Promise<void> {
    try {
      const stats: LibraryStorageStats = await StorageService.stats();
      this.storageAudio = Format.storageSize(stats.audioBytes);
      this.storageCover = Format.storageSize(stats.coverBytes);
      this.storageLyric = stats.lyricCount > 0 ?
        `${Format.storageSize(stats.lyricBytes)} · ${stats.lyricCount} 首` :
        Format.storageSize(stats.lyricBytes);
      this.storageLocal = `${stats.localFileCount} / ${stats.trackCount}`;
      this.storagePending = `${stats.pendingAudio} 音频 · ${stats.pendingCover} 封面`;
      this.storageMissing = `${stats.missingCount}`;
      this.storageFree = this.formatDeviceBytes(stats.freeBytes);
      this.storageTotal = this.formatDeviceBytes(stats.totalBytes);
      if (stats.totalBytes >= 0 && stats.freeBytes >= 0) {
        this.storageUsed = this.formatDeviceBytes(Math.max(0, stats.totalBytes - stats.freeBytes));
      } else {
        this.storageUsed = '—';
      }
      Logger.info(SETTINGS_TAG,
        `storage audio=${this.storageAudio} cover=${this.storageCover} lyric=${this.storageLyric} ` +
          `used=${this.storageUsed} total=${this.storageTotal} free=${this.storageFree}`);
    } catch (error) {
      Logger.error(SETTINGS_TAG, `reloadStorage failed: ${JSON.stringify(error)}`);
    }
  }

  /** 设备空间字节；未知显示 —。 */
  private formatDeviceBytes(bytes: number): string {
    if (!Number.isFinite(bytes) || bytes < 0) {
      return '—';
    }
    return Format.storageSize(bytes);
  }

  private async cleanupStorage(): Promise<void> {
    if (this.storageBusy) {
      return;
    }
    this.storageBusy = true;
    try {
      const result: CleanupResult = await StorageService.cleanup();
      LibraryEvents.notify();
      promptAction.showToast({
        message: `已清理 ${result.tracksRemoved} 首失效曲、${result.filesRemoved} 个文件`
      });
      await this.reloadStorage();
    } catch (error) {
      const err = error as Error;
      promptAction.showToast({ message: `清理失败：${err.message}` });
    } finally {
      this.storageBusy = false;
    }
  }

  private async loadPrefs(): Promise<void> {
    this.lyricFontSize = await AppSettings.lyricFontSize();
    this.bilingualMode = await AppSettings.lyricBilingualMode();
    this.lyricFocusSizeMode = await AppSettings.lyricFocusSizeMode();
    this.desktopLyricSupported = PlayerService.get().isDesktopLyricSupported();
    this.desktopLyric = await AppSettings.desktopLyricEnabled();
    this.albumArtAuto = await AppSettings.albumArtAutoDownload();
    this.albumArtSource = await AppSettings.albumArtSource();
    this.accentColor = await AppSettings.accentColor();
  }

  private albumArtSourceLabel(mode: string): string {
    if (mode === 'musicbrainz') {
      return 'MusicBrainz';
    }
    if (mode === 'china') {
      return '国内源';
    }
    return '自动';
  }

  private pickAlbumArtSource(mode: AlbumArtSourceMode): void {
    this.albumArtSource = mode;
    void AppSettings.setAlbumArtSource(mode);
  }

  private bilingualLabel(mode: string): string {
    if (mode === 'side') {
      return '并排';
    }
    if (mode === 'original') {
      return '仅原文';
    }
    return '上下';
  }

  private pickBilingual(mode: LyricBilingualMode): void {
    this.bilingualMode = mode;
    void AppSettings.setLyricBilingualMode(mode);
  }

  private focusSizeLabel(mode: string): string {
    return mode === 'uniform' ? '全部相同' : '放大当前行';
  }

  private pickFocusSize(mode: LyricFocusSizeMode): void {
    this.lyricFocusSizeMode = mode;
    void AppSettings.setLyricFocusSizeMode(mode);
  }

  private pickAccent(color: string): void {
    this.accentColor = color;
    void AppSettings.setAccentColor(color);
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

        Scroll() {
          Column({ space: 10 }) {
            Text('同步')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .margin({ top: 8, bottom: 4, left: 4 })

            Column({ space: 0 }) {
              Row() {
                Column({ space: 2 }) {
                  Text('自动同步')
                    .fontSize(15)
                    .fontColor($r('app.color.text_primary'))
                    .width('100%')
                  Text(this.pairedName.length > 0
                    ? `已配对「${this.pairedName}」`
                    : '配对电脑后，启动与回前台时自动同步')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .padding({ right: 12 })
                Toggle({ type: ToggleType.Switch, isOn: this.autoSync })
                  .selectedColor(this.accentColor)
                  .onChange((on: boolean) => {
                    this.sync.setAutoSyncEnabled(on);
                    this.autoSync = on;
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              Divider().color($r('app.color.divider'))

              Row() {
                Column({ space: 2 }) {
                  Text('同步内容')
                    .fontSize(15)
                    .fontColor($r('app.color.text_primary'))
                    .width('100%')
                  Text('曲库元数据与全部音频一并同步；未完成项下次自动或手动同步时继续')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              Divider().color($r('app.color.divider'))

              Row() {
                Text(this.pairedName.length > 0 ? '打开同步中心' : '去加入电脑')
                  .fontSize(15)
                  .fontColor(this.accentColor)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => {
                router.pushUrl({
                  url: this.pairedName.length > 0 ? 'pages/SyncPage' : 'pages/JoinPage'
                });
              })
            }
            .width('100%')
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))
            .clip(true)

            Text('本地存储')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .margin({ top: 8, bottom: 4, left: 4 })

            Column({ space: 0 }) {
              StorageStatRow({ title: '音频占用', value: this.storageAudio })
              Divider().color($r('app.color.divider'))
              StorageStatRow({ title: '封面占用', value: this.storageCover })
              Divider().color($r('app.color.divider'))
              StorageStatRow({ title: '歌词占用', value: this.storageLyric })
              Divider().color($r('app.color.divider'))
              StorageStatRow({ title: '已落盘 / 曲库', value: this.storageLocal })
              Divider().color($r('app.color.divider'))
              StorageStatRow({ title: '待下载', value: this.storagePending })
              Divider().color($r('app.color.divider'))
              Row() {
                Text(this.storageBusy ? '清理中…' : '清理失效与孤儿文件')
                  .fontSize(15)
                  .fontColor(this.storageBusy ? $r('app.color.text_secondary') : this.accentColor)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .enabled(!this.storageBusy)
              .onClick(() => {
                void this.cleanupStorage();
              })
            }
            .width('100%')
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))
            .clip(true)

            Text('专辑封面')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .margin({ top: 8, bottom: 4, left: 4 })

            Column({ space: 0 }) {
              Row() {
                Column({ space: 2 }) {
                  Text('自动下载封面')
                    .fontSize(15)
                    .fontColor($r('app.color.text_primary'))
                    .width('100%')
                  Text('播放无封面歌曲时在线搜索；先 MusicBrainz，失败后国内源')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .padding({ right: 12 })
                Toggle({ type: ToggleType.Switch, isOn: this.albumArtAuto })
                  .selectedColor(this.accentColor)
                  .onChange((on: boolean) => {
                    this.albumArtAuto = on;
                    void AppSettings.setAlbumArtAutoDownload(on);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              Divider().color($r('app.color.divider'))

              Column({ space: 8 }) {
                Text('封面来源')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                Row({ space: 8 }) {
                  ForEach(['auto', 'musicbrainz', 'china'], (mode: string) => {
                    Text(this.albumArtSourceLabel(mode))
                      .fontSize(12)
                      .fontColor(this.albumArtSource === mode ? '#FFFFFFFF' : $r('app.color.text_secondary'))
                      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                      .borderRadius(14)
                      .backgroundColor(this.albumArtSource === mode ? this.accentColor : '#12000000')
                      .onClick(() => this.pickAlbumArtSource(mode as AlbumArtSourceMode))
                  }, (mode: string) => `aa_${mode}`)
                }
                .width('100%')
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }
            .width('100%')
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))
            .clip(true)

            Text('播放与歌词')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .margin({ top: 8, bottom: 4, left: 4 })

            Column({ space: 0 }) {
              Column({ space: 8 }) {
                Text('双语歌词布局')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                Row({ space: 8 }) {
                  ForEach(['stack', 'side', 'original'], (mode: string) => {
                    Text(this.bilingualLabel(mode))
                      .fontSize(12)
                      .fontColor(this.bilingualMode === mode ? '#FFFFFFFF' : $r('app.color.text_secondary'))
                      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                      .borderRadius(14)
                      .backgroundColor(this.bilingualMode === mode ? this.accentColor : '#12000000')
                      .onClick(() => this.pickBilingual(mode as LyricBilingualMode))
                  }, (mode: string) => `bi_${mode}`)
                }
                .width('100%')
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              if (this.desktopLyricSupported) {
                Divider().color($r('app.color.divider'))

                Row() {
                  Column({ space: 2 }) {
                    Text('系统桌面歌词')
                      .fontSize(15)
                      .fontColor($r('app.color.text_primary'))
                      .width('100%')
                    Text('退到后台时显示系统悬浮歌词（API 23+）')
                      .fontSize(12)
                      .fontColor($r('app.color.text_secondary'))
                      .width('100%')
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  .padding({ right: 12 })
                  Toggle({ type: ToggleType.Switch, isOn: this.desktopLyric })
                    .selectedColor(this.accentColor)
                    .onChange((on: boolean) => {
                      this.desktopLyric = on;
                      void PlayerService.get().setDesktopLyricEnabled(on);
                    })
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              }

              Divider().color($r('app.color.divider'))

              Column({ space: 8 }) {
                Row() {
                  Text('歌词字号')
                    .fontSize(15)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1)
                  Text(`${this.lyricFontSize}`)
                    .fontSize(13)
                    .fontColor($r('app.color.text_secondary'))
                }
                .width('100%')
                Slider({
                  value: this.lyricFontSize,
                  min: 16,
                  max: 28,
                  step: 1,
                  style: SliderStyle.OutSet
                })
                  .selectedColor(this.accentColor)
                  .trackThickness(3)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    const size = Math.round(value);
                    this.lyricFontSize = size;
                    if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                      void AppSettings.setLyricFontSize(size);
                    }
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              Divider().color($r('app.color.divider'))

              Column({ space: 8 }) {
                Text('当前行字号')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                Text('播放时是否把正在唱的那一行显示得更大')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
                  .width('100%')
                Row({ space: 8 }) {
                  ForEach(['uniform', 'enlarge'], (mode: string) => {
                    Text(this.focusSizeLabel(mode))
                      .fontSize(12)
                      .fontColor(this.lyricFocusSizeMode === mode ? '#FFFFFFFF' : $r('app.color.text_secondary'))
                      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                      .borderRadius(14)
                      .backgroundColor(this.lyricFocusSizeMode === mode ? this.accentColor : '#12000000')
                      .onClick(() => this.pickFocusSize(mode as LyricFocusSizeMode))
                  }, (mode: string) => `focus_${mode}`)
                }
                .width('100%')
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }
            .width('100%')
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))
            .clip(true)

            Text('外观')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .margin({ top: 8, bottom: 4, left: 4 })

            Column({ space: 0 }) {
              Column({ space: 10 }) {
                Text('强调色')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                Row({ space: 10 }) {
                  ForEach(ACCENT_PRESETS, (color: string) => {
                    Column()
                      .width(28)
                      .height(28)
                      .borderRadius(14)
                      .backgroundColor(color)
                      .border({
                        width: this.accentColor === color ? 2 : 0,
                        color: $r('app.color.text_primary')
                      })
                      .onClick(() => this.pickAccent(color))
                  }, (color: string) => color)
                }
                .width('100%')
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              Divider().color($r('app.color.divider'))

              Row() {
                Column({ space: 2 }) {
                  Text('主题')
                    .fontSize(15)
                    .fontColor($r('app.color.text_primary'))
                    .width('100%')
                  Text('跟随系统深浅色；播放页使用封面主色')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Text('系统')
                  .fontSize(13)
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }
            .width('100%')
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))
            .clip(true)

            Text('点击播放页封面可查看歌曲详情；音乐库「评分」页可按星级筛选。')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(18)
              .width('100%')
              .padding({ left: 8, right: 8, top: 4, bottom: 24 })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 4, bottom: 24 })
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
