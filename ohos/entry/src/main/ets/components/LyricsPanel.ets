import { promptAction } from '@kit.ArkUI';
import { LyricDocument, LyricLine } from '../model/Lyric';
import { LyricService } from '../service/LyricService';

/**
 * 歌词面板：当前行高亮、自动滚动、点击跳转、双语显示和偏移调整。
 */
@Component
export struct LyricsPanel {
  @Prop @Watch('onTrackChanged') trackId: string = '';
  @Prop @Watch('onPositionChanged') playPosition: number = 0;
  onSeek: (positionMs: number) => void = (positionMs: number) => {};

  @State private lines: LyricLine[] = [];
  @State private synced: boolean = false;
  @State private hasLyrics: boolean = false;
  @State private currentIndex: number = -1;
  @State private offsetMs: number = 0;
  @State private autoFollow: boolean = true;
  @State private loading: boolean = false;

  private document: LyricDocument = new LyricDocument();
  private scroller: Scroller = new Scroller();
  private resumeTimer: number = -1;

  aboutToAppear(): void {
    this.loadLyrics();
  }

  aboutToDisappear(): void {
    if (this.resumeTimer >= 0) {
      clearTimeout(this.resumeTimer);
      this.resumeTimer = -1;
    }
  }

  onTrackChanged(): void {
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
      return;
    }
    this.loading = true;
    try {
      const document: LyricDocument = await LyricService.load(this.trackId);
      this.document = document;
      this.lines = document.lines;
      this.synced = document.synced;
      this.hasLyrics = document.lines.length > 0;
      this.offsetMs = document.offsetMs;
      this.currentIndex = LyricService.currentIndex(document, this.playPosition);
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
    if (!this.autoFollow) {
      return;
    }
    this.autoFollow = false;
    if (this.resumeTimer >= 0) {
      clearTimeout(this.resumeTimer);
    }
    this.resumeTimer = setTimeout(() => {
      this.autoFollow = true;
      this.resumeTimer = -1;
      this.scrollTo(this.currentIndex, true);
    }, 5000);
  }

  private seekToLine(line: LyricLine): void {
    if (!this.synced) {
      return;
    }
    this.onSeek(line.timeMs + this.offsetMs);
  }

  private async adjustOffset(delta: number): Promise<void> {
    this.offsetMs += delta;
    this.document.offsetMs = this.offsetMs;
    await LyricService.setOffset(this.trackId, this.offsetMs);
    const index: number = LyricService.currentIndex(this.document, this.playPosition);
    this.currentIndex = index;
    this.scrollTo(index, true);
  }

  private async importLyric(): Promise<void> {
    const imported: boolean = await LyricService.importLrc(this.trackId);
    if (imported) {
      await this.loadLyrics();
      promptAction.showToast({ message: '歌词已导入' });
    } else {
      promptAction.showToast({ message: '未导入歌词' });
    }
  }

  @Builder
  emptyView() {
    Column({ space: 14 }) {
      Text('暂无歌词')
        .fontSize(15)
        .fontColor('#B3FFFFFF')
      Button('导入 LRC')
        .fontSize(14)
        .height(36)
        .backgroundColor('#26FFFFFF')
        .fontColor('#FFFFFFFF')
        .onClick(() => this.importLyric())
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
              .fontSize(index === this.currentIndex ? 20 : 16)
              .fontWeight(index === this.currentIndex ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(index === this.currentIndex ? '#FFFFFFFF' : '#8CFFFFFF')
              .width('100%')
              .textAlign(TextAlign.Center)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (line.translation.length > 0) {
              Text(line.translation)
                .fontSize(index === this.currentIndex ? 15 : 13)
                .fontColor(index === this.currentIndex ? '#B3FFFFFF' : '#59FFFFFF')
                .width('100%')
                .textAlign(TextAlign.Center)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: index === this.currentIndex ? 14 : 9, bottom: index === this.currentIndex ? 14 : 9 })
          .onClick(() => this.seekToLine(line))
        }
      }, (line: LyricLine, index: number) => `${index}_${line.timeMs}`)
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pauseFollow();
      }
    })
  }

  @Builder
  offsetBar() {
    Row({ space: 6 }) {
      Button('-0.5s')
        .fontSize(12)
        .height(30)
        .padding({ left: 8, right: 8 })
        .backgroundColor('#1FFFFFFF')
        .fontColor('#E6FFFFFF')
        .onClick(() => {
          this.adjustOffset(-500);
        })
      Text(`${this.offsetMs} ms`)
        .fontSize(12)
        .fontColor('#B3FFFFFF')
        .width(62)
        .textAlign(TextAlign.Center)
      Button('+0.5s')
        .fontSize(12)
        .height(30)
        .padding({ left: 8, right: 8 })
        .backgroundColor('#1FFFFFFF')
        .fontColor('#E6FFFFFF')
        .onClick(() => {
          this.adjustOffset(500);
        })
      Button('导入')
        .fontSize(12)
        .height(30)
        .padding({ left: 8, right: 8 })
        .backgroundColor('#1FFFFFFF')
        .fontColor('#E6FFFFFF')
        .onClick(() => this.importLyric())
      Button('回到当前')
        .fontSize(12)
        .height(30)
        .padding({ left: 8, right: 8 })
        .backgroundColor('#1FFFFFFF')
        .fontColor('#E6FFFFFF')
        .onClick(() => {
          this.autoFollow = true;
          this.scrollTo(this.currentIndex, true);
        })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 6, bottom: 4 })
  }

  build() {
    Column() {
      if (!this.hasLyrics) {
        this.emptyView()
      } else {
        this.lyricList()
        this.offsetBar()
      }
    }
    .width('100%')
    .height('100%')
  }
}
