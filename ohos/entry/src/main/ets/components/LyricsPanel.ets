import { promptAction, router } from '@kit.ArkUI';
import { NavigationState } from '../common/NavigationState';
import { LyricDocument, LyricLine } from '../model/Lyric';
import { Track } from '../model/Track';
import { LyricService } from '../service/LyricService';
import { PlayerService } from '../service/PlayerService';
import { AppIcon } from './Icons';

/**
 * 沉浸式歌词面板：逐行淡化、当前行高亮、悬浮工具栏、偏移滑杆和自动跟随控制。
 */
@Component
export struct LyricsPanel {
  @Prop @Watch('onTrackChanged') trackId: string = '';
  @Prop @Watch('onPositionChanged') playPosition: number = 0;
  @Prop @Watch('onReloadToken') reloadToken: number = 0;
  @Prop accentColor: string = '#7C93FF';
  onSeek: (positionMs: number) => void = (positionMs: number) => {};
  onLyricsChanged: () => void = () => {};

  @State private lines: LyricLine[] = [];
  @State private synced: boolean = false;
  @State private hasLyrics: boolean = false;
  @State private currentIndex: number = -1;
  @State private offsetMs: number = 0;
  @State private autoFollow: boolean = true;
  @State private loading: boolean = false;
  @State private showOffset: boolean = false;
  @State private toolbarVisible: boolean = false;

  private document: LyricDocument = new LyricDocument();
  private scroller: Scroller = new Scroller();
  private resumeTimer: number = -1;
  private toolbarTimer: number = -1;

  aboutToAppear(): void {
    this.loadLyrics();
  }

  aboutToDisappear(): void {
    if (this.resumeTimer >= 0) {
      clearTimeout(this.resumeTimer);
      this.resumeTimer = -1;
    }
    this.clearToolbarTimer();
  }

  onTrackChanged(): void {
    this.showOffset = false;
    this.toolbarVisible = false;
    this.clearToolbarTimer();
    this.autoFollow = true;
    this.loadLyrics();
  }

  onReloadToken(): void {
    this.showOffset = false;
    this.toolbarVisible = false;
    this.clearToolbarTimer();
    this.loadLyrics();
  }

  onPositionChanged(): void {
    if (!this.hasLyrics || !this.synced || this.lines.length === 0) {
      return;
    }
    const index: number = LyricService.currentIndex(this.document, this.playPosition);
    if (index === this.currentIndex) {
      return;
    }
    this.currentIndex = index;
    if (this.autoFollow) {
      this.scrollTo(index, true);
    }
  }

  private async loadLyrics(): Promise<void> {
    if (this.trackId.length === 0) {
      this.hasLyrics = false;
      this.lines = [];
      this.currentIndex = -1;
      return;
    }
    this.loading = true;
    this.hasLyrics = false;
    this.lines = [];
    this.currentIndex = -1;
    try {
      const document: LyricDocument = await LyricService.load(this.trackId);
      this.document = document;
      this.lines = document.lines;
      this.synced = document.synced;
      this.hasLyrics = document.lines.length > 0;
      this.offsetMs = document.offsetMs;
      this.currentIndex = LyricService.currentIndex(document, this.playPosition);
      this.autoFollow = true;
      this.scrollTo(this.currentIndex, false);
    } finally {
      this.loading = false;
    }
  }

  private scrollTo(index: number, smooth: boolean): void {
    if (index < 0 || index >= this.lines.length) {
      return;
    }
    try {
      this.scroller.scrollToIndex(index, smooth, ScrollAlign.CENTER);
    } catch (error) {
      // 列表尚未完成布局时忽略滚动请求。
    }
  }

  private pauseFollow(): void {
    this.autoFollow = false;
    if (this.resumeTimer >= 0) {
      clearTimeout(this.resumeTimer);
    }
    this.resumeTimer = setTimeout(() => {
      this.resumeTimer = -1;
      this.autoFollow = true;
      this.scrollTo(this.currentIndex, true);
    }, 5000);
  }

  private resumeFollow(): void {
    if (this.resumeTimer >= 0) {
      clearTimeout(this.resumeTimer);
      this.resumeTimer = -1;
    }
    this.autoFollow = true;
    this.scrollTo(this.currentIndex, true);
  }

  private clearToolbarTimer(): void {
    if (this.toolbarTimer >= 0) {
      clearTimeout(this.toolbarTimer);
      this.toolbarTimer = -1;
    }
  }

  private resetToolbarTimer(): void {
    this.clearToolbarTimer();
    if (this.showOffset) {
      return;
    }
    this.toolbarTimer = setTimeout(() => {
      this.toolbarTimer = -1;
      if (!this.showOffset) {
        this.toolbarVisible = false;
      }
    }, 3000);
  }

  /**
   * 歌词区域有任何触摸时显示工具栏，并从最后一次事件重新计时 3 秒。
   */
  private showToolbar(): void {
    if (!this.toolbarVisible) {
      this.toolbarVisible = true;
    }
    this.resetToolbarTimer();
  }

  private toggleOffset(): void {
    animateTo({ duration: 200, curve: Curve.EaseInOut }, () => {
      this.showOffset = !this.showOffset;
    });
    this.showToolbar();
  }

  private closeOffset(): void {
    if (!this.showOffset) {
      return;
    }
    animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
      this.showOffset = false;
    });
    this.showToolbar();
  }

  private seekToLine(line: LyricLine, index: number): void {
    if (!this.synced) {
      return;
    }
    this.resumeFollow();
    this.currentIndex = index;
    this.scrollTo(index, true);
    this.onSeek(line.timeMs + this.offsetMs);
  }

  private isCurrent(index: number): boolean {
    return this.synced && index === this.currentIndex;
  }

  private lineColor(index: number): string {
    if (!this.synced || this.currentIndex < 0) {
      return '#B3FFFFFF';
    }
    const distance: number = Math.abs(index - this.currentIndex);
    if (distance === 0) {
      return '#FFFFFFFF';
    }
    if (distance === 1) {
      return '#A6FFFFFF';
    }
    if (distance === 2) {
      return '#73FFFFFF';
    }
    return '#40FFFFFF';
  }

  private lineSize(index: number): number {
    if (!this.synced || this.currentIndex < 0) {
      return 16;
    }
    const distance: number = Math.abs(index - this.currentIndex);
    if (distance === 0) {
      return 22;
    }
    if (distance === 1) {
      return 17;
    }
    return 15;
  }

  private translationColor(index: number): string {
    if (!this.synced || this.currentIndex < 0) {
      return '#80FFFFFF';
    }
    const distance: number = Math.abs(index - this.currentIndex);
    if (distance === 0) {
      return '#B3FFFFFF';
    }
    if (distance === 1) {
      return '#73FFFFFF';
    }
    return '#40FFFFFF';
  }

  private translationSize(index: number): number {
    return this.isCurrent(index) ? 15 : 13;
  }

  private onOffsetChange(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
      this.setOffsetValue(value, true);
    } else {
      this.setOffsetValue(value, false);
    }
  }

  private setOffsetValue(value: number, persist: boolean): void {
    const rounded: number = Math.round(value / 100) * 100;
    this.offsetMs = Math.min(5000, Math.max(-5000, rounded));
    this.document.offsetMs = this.offsetMs;
    const index: number = LyricService.currentIndex(this.document, this.playPosition);
    this.currentIndex = index;
    if (persist) {
      this.autoFollow = true;
      this.scrollTo(index, true);
      LyricService.setOffset(this.trackId, this.offsetMs).catch(() => {});
    }
  }

  private async importLyric(): Promise<void> {
    const imported: boolean = await LyricService.importLrc(this.trackId);
    if (imported) {
      await this.loadLyrics();
      this.onLyricsChanged();
      promptAction.showToast({ message: '歌词已导入' });
    } else {
      promptAction.showToast({ message: '未导入歌词' });
    }
  }

  private openSearch(): void {
    if (this.trackId.length === 0) {
      return;
    }
    NavigationState.lyricSearchTrackId = this.trackId;
    const track: Track | null = PlayerService.get().currentTrack();
    if (track !== null && track.id === this.trackId) {
      NavigationState.lyricSearchArtist = track.artist;
      NavigationState.lyricSearchTitle = track.title;
    } else {
      NavigationState.lyricSearchArtist = '';
      NavigationState.lyricSearchTitle = '';
    }
    router.pushUrl({ url: 'pages/LyricSearchPage' });
  }

  @Builder
  lyricToolbar() {
    Row({ space: 2 }) {
      AppIcon({
        source: $r('app.media.ic_search'),
        iconSize: 22,
        color: '#E6FFFFFF',
        label: '在线搜索歌词',
        hitSize: 42,
        onTap: () => this.openSearch()
      })
      AppIcon({
        source: $r('app.media.ic_tune'),
        iconSize: 22,
        color: this.showOffset ? this.accentColor : '#E6FFFFFF',
        label: '调整歌词偏移',
        hitSize: 42,
        onTap: () => this.toggleOffset()
      })
    }
    .padding({ left: 6, right: 6, top: 5, bottom: 5 })
    .borderRadius(26)
    .backgroundColor('#24FFFFFF')
    .backdropBlur(28)
    .transition(TransitionEffect.OPACITY.animation({ duration: 150 }))
    .onTouch((event: TouchEvent) => {
      this.showToolbar();
    })
  }

  @Builder
  followChip() {
    Row({ space: 6 }) {
      Image($r('app.media.ic_my_location'))
        .width(14)
        .height(14)
        .fillColor('#101116')
        .draggable(false)
      Text('回到当前')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor('#101116')
    }
    .padding({ left: 11, right: 13, top: 7, bottom: 7 })
    .borderRadius(18)
    .backgroundColor(this.accentColor)
    .onClick(() => {
      this.showToolbar();
      this.resumeFollow();
    })
  }

  @Builder
  offsetPanel() {
    Column({ space: 8 }) {
      Row() {
        Text('歌词偏移')
          .fontSize(13)
          .fontColor('#FFFFFFFF')
        Blank()
        Text(`${this.offsetMs > 0 ? '+' : ''}${this.offsetMs} ms`)
          .fontSize(12)
          .fontColor('#B3FFFFFF')
        if (this.offsetMs !== 0) {
          Text('重置')
            .fontSize(12)
            .fontColor(this.accentColor)
            .padding({ left: 12 })
            .onClick(() => this.setOffsetValue(0, true))
        }
      }
      .width('100%')

      Slider({
        value: this.offsetMs,
        min: -5000,
        max: 5000,
        step: 100,
        style: SliderStyle.OutSet
      })
        .selectedColor(this.accentColor)
        .trackColor('#33FFFFFF')
        .blockColor('#FFFFFFFF')
        .trackThickness(3)
        .onChange((value: number, mode: SliderChangeMode) => {
          this.onOffsetChange(value, mode);
        })

      Row() {
        Text('-0.5s')
          .fontSize(11)
          .fontColor('#B3FFFFFF')
          .padding({ top: 4, bottom: 4 })
          .onClick(() => this.setOffsetValue(this.offsetMs - 500, true))
        Blank()
        Text('拖动调整，保存后下次继续生效')
          .fontSize(10)
          .fontColor('#66FFFFFF')
        Blank()
        Text('+0.5s')
          .fontSize(11)
          .fontColor('#B3FFFFFF')
          .padding({ top: 4, bottom: 4 })
          .onClick(() => this.setOffsetValue(this.offsetMs + 500, true))
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 10 })
    .borderRadius(18)
    .backgroundColor('#F216181F')
    .transition(TransitionEffect.OPACITY.animation({ duration: 180 }))
    .onTouch((event: TouchEvent) => {
      this.showToolbar();
    })
  }


  @Builder
  unsyncedChip() {
    Text('纯文本歌词 · 无法同步滚动')
      .fontSize(10)
      .fontColor('#99FFFFFF')
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .borderRadius(10)
      .backgroundColor('#1FFFFFFF')
      .margin({ top: 8 })
  }

  @Builder
  loadingView() {
    Column({ space: 14 }) {
      LoadingProgress()
        .width(38)
        .height(38)
        .color('#B3FFFFFF')
      Text('正在加载歌词')
        .fontSize(13)
        .fontColor('#99FFFFFF')
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  emptyView() {
    Column({ space: 20 }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle()
          .width(88)
          .height(88)
          .fill('#14FFFFFF')
        Image($r('app.media.ic_lyrics'))
          .width(38)
          .height(38)
          .fillColor('#B3FFFFFF')
          .draggable(false)
      }
      Column({ space: 6 }) {
        Text('这首歌还没有歌词')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFFFF')
        Text('可以联网搜索，或导入本地 LRC 文件')
          .fontSize(12)
          .fontColor('#80FFFFFF')
      }
      Row({ space: 10 }) {
        Button('在线搜索')
          .height(38)
          .fontSize(13)
          .fontColor('#101116')
          .backgroundColor('#FFFFFFFF')
          .borderRadius(19)
          .padding({ left: 20, right: 20 })
          .onClick(() => this.openSearch())
        Button('导入 LRC')
          .height(38)
          .fontSize(13)
          .fontColor('#FFFFFFFF')
          .backgroundColor('#1FFFFFFF')
          .borderRadius(19)
          .padding({ left: 20, right: 20 })
          .onClick(() => this.importLyric())
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  lyricList() {
    List({ scroller: this.scroller }) {
      ForEach(this.lines, (line: LyricLine, index: number) => {
        ListItem() {
          Column({ space: 4 }) {
            Text(line.text)
              .fontSize(this.lineSize(index))
              .fontWeight(this.isCurrent(index) ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.lineColor(index))
              .width('100%')
              .textAlign(TextAlign.Center)
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (line.translation.length > 0) {
              Text(line.translation)
                .fontSize(this.translationSize(index))
                .fontColor(this.translationColor(index))
                .width('100%')
                .textAlign(TextAlign.Center)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .width('100%')
          .padding({
            left: 20,
            right: 20,
            top: this.isCurrent(index) ? 14 : 9,
            bottom: this.isCurrent(index) ? 14 : 9
          })
          .onClick(() => this.seekToLine(line, index))
        }
      }, (line: LyricLine, index: number) => `${index}_${line.timeMs}`)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .contentStartOffset(64)
    .contentEndOffset(this.showOffset ? 280 : 120)
    .onTouch((event: TouchEvent) => {
      this.showToolbar();
      if (event.type === TouchType.Move) {
        this.pauseFollow();
      }
    })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.loading && !this.hasLyrics) {
        this.loadingView()
      } else if (!this.hasLyrics) {
        this.emptyView()
      } else {
        this.lyricList()

        if (!this.synced) {
          Stack({ alignContent: Alignment.Top }) {
            this.unsyncedChip()
          }
          .width('100%')
          .height('100%')
          .hitTestBehavior(HitTestMode.None)
        }

        Column({ space: 8 }) {
          if (!this.autoFollow && this.synced) {
            this.followChip()
          }
          if (this.toolbarVisible) {
            this.lyricToolbar()
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 12 })
        .alignItems(HorizontalAlign.Center)

        if (this.showOffset) {
          Stack({ alignContent: Alignment.Bottom }) {
            // 偏移面板打开时，面板外的任何点击都会关闭它。
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#00000000')
              .onClick(() => this.closeOffset())
            Column() {
              this.offsetPanel()
            }
            .width('100%')
            .padding({ left: 16, right: 16, bottom: 12 })
            .onClick(() => {
            })
          }
          .width('100%')
          .height('100%')
        }
      }
    }
    .width('100%')
    .height('100%')
  }
}
