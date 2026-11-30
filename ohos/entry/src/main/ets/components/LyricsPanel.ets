import { router } from '@kit.ArkUI';
import { AppSettings } from '../common/AppSettings';
import { NavigationState } from '../common/NavigationState';
import { LyricDocument, LyricLine, LyricWord } from '../model/Lyric';
import { Track } from '../model/Track';
import { LyricEvents } from '../service/LyricEvents';
import { LyricService } from '../service/LyricService';
import { LrcParser } from '../service/LrcParser';
import { LyricTextSegment, LyricWrap, WrappedLyricLine } from '../service/LyricWrap';
import { PlayerService } from '../service/PlayerService';
import { AppIcon } from './Icons';

/** 歌词列表左右内边距合计（vp），与 ListItem padding 一致。 */
const LYRIC_HORIZONTAL_PADDING: number = 40;
/** 并排模式下原文/译文间距（vp）。 */
const LYRIC_SIDE_GAP: number = 12;

/**
 * 沉浸式歌词面板：逐行淡化、切行渐变过渡、当前行高亮、Enhanced 逐字进度、悬浮工具栏、字号/偏移滑杆。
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
  @State private markedNone: boolean = false;
  @State private currentIndex: number = -1;
  @State private currentWordIndex: number = -1;
  @State private offsetMs: number = 0;
  @State private autoFollow: boolean = true;
  @State private loading: boolean = false;
  @State private showOffset: boolean = false;
  @State private toolbarVisible: boolean = false;
  @State private baseFontSize: number = 22;
  @State private bilingualMode: string = 'stack';
  /** uniform=全部相同；enlarge=放大当前行。 */
  @State private focusSizeMode: string = 'enlarge';
  @State private wrappedLines: WrappedLyricLine[] = [];
  @State private panelWidthVp: number = 0;

  private document: LyricDocument = new LyricDocument();
  private scroller: Scroller = new Scroller();
  private resumeTimer: number = -1;
  private toolbarTimer: number = -1;
  private lyricListener: (changedTrackId: string) => void = (changedTrackId: string) => {
    if (changedTrackId.length === 0 || changedTrackId === this.trackId) {
      this.loadLyrics();
    }
  };

  aboutToAppear(): void {
    LyricEvents.subscribe(this.lyricListener);
    void this.reloadFontSize();
    this.loadLyrics();
  }

  private async reloadFontSize(): Promise<void> {
    this.baseFontSize = await AppSettings.lyricFontSize();
    this.bilingualMode = await AppSettings.lyricBilingualMode();
    this.focusSizeMode = await AppSettings.lyricFocusSizeMode();
    this.rebuildWrappedLines();
  }

  private enlargeCurrentLine(): boolean {
    return this.focusSizeMode !== 'uniform';
  }

  /**
   * 按当前行最大字号预切分，切行只改字号/透明度，折行点不变。
   */
  private rebuildWrappedLines(): void {
    if (this.lines.length === 0) {
      this.wrappedLines = [];
      return;
    }
    const contentWidth: number = Math.max(120, this.panelWidthVp - LYRIC_HORIZONTAL_PADDING);
    let primaryWidth: number = contentWidth;
    let translationWidth: number = contentWidth;
    if (this.sideBySide()) {
      primaryWidth = contentWidth * 0.48;
      translationWidth = Math.max(40, contentWidth - primaryWidth - LYRIC_SIDE_GAP);
    }
    const primaryFont: number = this.baseFontSize;
    const translationFont: number = Math.max(12, this.baseFontSize - 7);
    this.wrappedLines = LyricWrap.wrapDocument(
      this.lines,
      primaryWidth,
      primaryFont,
      translationWidth,
      translationFont
    );
  }

  private wrappedAt(index: number): WrappedLyricLine {
    if (index >= 0 && index < this.wrappedLines.length) {
      return this.wrappedLines[index];
    }
    const fallback = new WrappedLyricLine();
    if (index >= 0 && index < this.lines.length) {
      fallback.primary = [new LyricTextSegment(this.lines[index].text)];
      if (this.lines[index].translation.length > 0) {
        fallback.translation = [new LyricTextSegment(this.lines[index].translation)];
      }
    }
    return fallback;
  }

  private onPanelWidthChanged(widthVp: number): void {
    if (widthVp <= 0) {
      return;
    }
    if (Math.abs(widthVp - this.panelWidthVp) < 1) {
      return;
    }
    this.panelWidthVp = widthVp;
    this.rebuildWrappedLines();
  }

  private showTranslation(): boolean {
    return this.bilingualMode === 'stack' || this.bilingualMode === 'side';
  }

  private sideBySide(): boolean {
    return this.bilingualMode === 'side';
  }

  aboutToDisappear(): void {
    LyricEvents.unsubscribe(this.lyricListener);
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
    void this.reloadFontSize();
    this.loadLyrics();
  }

  onPositionChanged(): void {
    if (!this.hasLyrics || !this.synced || this.lines.length === 0) {
      return;
    }
    const index: number = LyricService.currentIndex(this.document, this.playPosition);
    if (index !== this.currentIndex) {
      this.setCurrentIndex(index, true);
      if (this.autoFollow) {
        this.scrollTo(index, true);
      }
    } else {
      this.refreshWordIndex(index);
    }
  }

  /**
   * 切换当前行；带动画时字号/颜色/透明度渐变过渡。
   */
  private setCurrentIndex(index: number, animated: boolean): void {
    if (index === this.currentIndex) {
      this.refreshWordIndex(index);
      return;
    }
    if (animated && this.synced) {
      animateTo({ duration: 320, curve: Curve.EaseInOut }, () => {
        this.currentIndex = index;
        this.refreshWordIndex(index);
      });
    } else {
      this.currentIndex = index;
      this.refreshWordIndex(index);
    }
  }

  private refreshWordIndex(lineIndex: number): void {
    if (lineIndex < 0 || lineIndex >= this.lines.length) {
      this.currentWordIndex = -1;
      return;
    }
    this.currentWordIndex = LrcParser.wordIndexAt(this.lines[lineIndex], this.playPosition, this.offsetMs);
  }

  private wordColor(lineIndex: number, wordIndex: number): string {
    if (!this.isCurrent(lineIndex)) {
      return this.lineColor(lineIndex);
    }
    return wordIndex <= this.currentWordIndex ? this.accentColor : '#66FFFFFF';
  }

  private async loadLyrics(): Promise<void> {
    if (this.trackId.length === 0) {
      this.hasLyrics = false;
      this.markedNone = false;
      this.lines = [];
      this.wrappedLines = [];
      this.currentIndex = -1;
      return;
    }
    this.loading = true;
    this.hasLyrics = false;
    this.lines = [];
    this.wrappedLines = [];
    this.currentIndex = -1;
    try {
      this.markedNone = await LyricService.isMarkedNone(this.trackId);
      const document: LyricDocument = await LyricService.load(this.trackId);
      this.document = document;
      this.lines = document.lines;
      this.synced = document.synced;
      this.hasLyrics = document.lines.length > 0;
      this.offsetMs = document.offsetMs;
      this.rebuildWrappedLines();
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
    this.setCurrentIndex(index, true);
    this.scrollTo(index, true);
    this.onSeek(line.timeMs + this.offsetMs);
  }

  private isCurrent(index: number): boolean {
    return this.synced && index === this.currentIndex;
  }

  private lineColor(index: number): string {
    // 透明度交给 opacity 做渐变动画，颜色只区分当前行与邻近行。
    if (!this.synced || this.currentIndex < 0) {
      return '#FFFFFFFF';
    }
    return this.isCurrent(index) ? '#FFFFFFFF' : '#E6FFFFFF';
  }

  private lineSize(index: number): number {
    const base: number = this.baseFontSize;
    if (!this.enlargeCurrentLine()) {
      return base;
    }
    if (!this.synced || this.currentIndex < 0) {
      return Math.max(14, base - 6);
    }
    const distance: number = Math.abs(index - this.currentIndex);
    if (distance === 0) {
      return base;
    }
    if (distance === 1) {
      return Math.max(14, base - 5);
    }
    return Math.max(13, base - 7);
  }

  private translationColor(index: number): string {
    if (!this.synced || this.currentIndex < 0) {
      return '#CCFFFFFF';
    }
    return this.isCurrent(index) ? '#FFFFFFFF' : '#CCFFFFFF';
  }

  private translationSize(index: number): number {
    const base: number = this.baseFontSize;
    if (!this.enlargeCurrentLine()) {
      return Math.max(12, base - 7);
    }
    return this.isCurrent(index) ? Math.max(12, base - 7) : Math.max(11, base - 9);
  }

  private onFontSizeChange(value: number, mode: SliderChangeMode): void {
    const size: number = Math.max(16, Math.min(28, Math.round(value)));
    if (size !== this.baseFontSize) {
      this.baseFontSize = size;
      this.rebuildWrappedLines();
    }
    if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
      void AppSettings.setLyricFontSize(size);
    }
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
    this.setCurrentIndex(index, persist);
    if (persist) {
      this.autoFollow = true;
      this.scrollTo(index, true);
      LyricService.setOffset(this.trackId, this.offsetMs).catch(() => {});
    }
  }

  /** 按与当前行距离计算透明度，配合切行动画形成淡入淡出。 */
  private lineOpacity(index: number): number {
    if (!this.synced || this.currentIndex < 0) {
      return 0.72;
    }
    const distance: number = Math.abs(index - this.currentIndex);
    if (distance === 0) {
      return 1;
    }
    if (distance === 1) {
      return 0.68;
    }
    if (distance === 2) {
      return 0.42;
    }
    return 0.28;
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
        label: '调整歌词字号与偏移',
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
  offsetPanel() {
    Column({ space: 10 }) {
      Column({ space: 8 }) {
        Row() {
          Text('歌词字号')
            .fontSize(13)
            .fontColor('#FFFFFFFF')
          Blank()
          Text(`${this.baseFontSize}`)
            .fontSize(12)
            .fontColor('#B3FFFFFF')
        }
        .width('100%')

        Slider({
          value: this.baseFontSize,
          min: 16,
          max: 28,
          step: 1,
          style: SliderStyle.OutSet
        })
          .selectedColor(this.accentColor)
          .trackColor('#33FFFFFF')
          .blockColor('#FFFFFFFF')
          .trackThickness(3)
          .onChange((value: number, mode: SliderChangeMode) => {
            this.onFontSizeChange(value, mode);
          })
      }
      .width('100%')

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
        Text(this.markedNone ? '已标记为无歌词' : '这首歌还没有歌词')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFFFF')
        Text(this.markedNone ? '可重新搜索，或保持无歌词' : '切歌后会自动搜索匹配歌词，也可手动搜索')
          .fontSize(12)
          .fontColor('#80FFFFFF')
      }
      Button('在线搜索')
        .height(38)
        .fontSize(13)
        .fontColor('#101116')
        .backgroundColor('#FFFFFFFF')
        .borderRadius(19)
        .padding({ left: 20, right: 20 })
        .onClick(() => this.openSearch())
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  primarySegmentText(segment: LyricTextSegment, index: number, segIndex: number, enhanced: boolean) {
    if (enhanced && segment.words.length > 0) {
      Text() {
        ForEach(segment.words, (word: LyricWord, wi: number) => {
          Span(word.text)
            .fontSize(this.lineSize(index))
            .fontWeight(FontWeight.Bold)
            .fontColor(this.wordColor(index, segment.wordOffset + wi))
        }, (word: LyricWord, wi: number) =>
          `w_${index}_${segIndex}_${segment.wordOffset + wi}_${word.timeMs}_${this.currentWordIndex}`)
      }
      .width('100%')
      .textAlign(this.sideBySide() ? TextAlign.End : TextAlign.Center)
      .opacity(this.lineOpacity(index))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else {
      Text(segment.text)
        .fontSize(this.lineSize(index))
        .fontWeight(this.isCurrent(index) ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.lineColor(index))
        .opacity(this.lineOpacity(index))
        .width('100%')
        .textAlign(this.sideBySide() ? TextAlign.End : TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .animation({ duration: 320, curve: Curve.EaseInOut })
    }
  }

  @Builder
  primaryLyricText(line: LyricLine, index: number) {
    Column({ space: 2 }) {
      ForEach(this.wrappedAt(index).primary, (segment: LyricTextSegment, segIndex: number) => {
        this.primarySegmentText(segment, index, segIndex, this.isCurrent(index) && line.words.length > 0)
      }, (segment: LyricTextSegment, segIndex: number) =>
        `p_${index}_${segIndex}_${segment.wordOffset}_${segment.text.length}`)
    }
    .width(this.sideBySide() ? '48%' : '100%')
  }

  @Builder
  translationSegments(index: number) {
    Column({ space: 2 }) {
      ForEach(this.wrappedAt(index).translation, (segment: LyricTextSegment, segIndex: number) => {
        Text(segment.text)
          .fontSize(this.translationSize(index))
          .fontColor(this.translationColor(index))
          .opacity(this.lineOpacity(index))
          .width('100%')
          .textAlign(this.sideBySide() ? TextAlign.Start : TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .animation({ duration: 320, curve: Curve.EaseInOut })
      }, (segment: LyricTextSegment, segIndex: number) =>
        `t_${index}_${segIndex}_${segment.text}`)
    }
    .width('100%')
  }

  @Builder
  lyricList() {
    List({ scroller: this.scroller }) {
      ForEach(this.lines, (line: LyricLine, index: number) => {
        ListItem() {
          Column({ space: 4 }) {
            if (this.sideBySide() && this.showTranslation() && line.translation.length > 0) {
              Row({ space: LYRIC_SIDE_GAP }) {
                this.primaryLyricText(line, index)
                Column() {
                  this.translationSegments(index)
                }
                .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
            } else {
              this.primaryLyricText(line, index)
              if (this.showTranslation() && line.translation.length > 0) {
                this.translationSegments(index)
              }
            }
          }
          .width('100%')
          .padding({
            left: 20,
            right: 20,
            top: this.isCurrent(index) ? 14 : 9,
            bottom: this.isCurrent(index) ? 14 : 9
          })
          .animation({ duration: 320, curve: Curve.EaseInOut })
          .gesture(
            LongPressGesture({ repeat: false })
              .onAction(() => this.seekToLine(line, index))
          )
        }
      }, (line: LyricLine, index: number) =>
        `${index}_${line.timeMs}_${line.words.length}_${this.wrappedAt(index).primary.length}_${index === this.currentIndex ? this.currentWordIndex : -1}`)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .contentStartOffset(64)
    .contentEndOffset(this.showOffset ? 360 : 120)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.onPanelWidthChanged(Number(newValue.width));
    })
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
