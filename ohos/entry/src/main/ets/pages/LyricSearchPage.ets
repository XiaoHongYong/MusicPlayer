import { promptAction, router } from '@kit.ArkUI';
import { Format } from '../common/Format';
import { NavigationState } from '../common/NavigationState';
import { SystemBars } from '../common/SystemBars';
import { LyricDocument, LyricLine, LyricRecord } from '../model/Lyric';
import { Track, trackArtist, trackTitle } from '../model/Track';
import { LyricRepository } from '../db/LyricRepository';
import { LyricSearchCacheEntry, LyricSearchCacheRepository } from '../db/LyricSearchCacheRepository';
import { TrackRepository } from '../db/TrackRepository';
import { LyricEvents } from '../service/LyricEvents';
import { LyricService } from '../service/LyricService';
import { LyricContent, LyricSearchService } from '../service/LyricSearchService';
import { PlayerService } from '../service/PlayerService';
import { MlLyricsInfo, MlSearchResult } from '../protocol/MlTypes';
import { AppIcon } from '../components/Icons';
import { CoverImage } from '../components/CoverImage';

const STARS: number[] = [1, 2, 3, 4, 5];
const BG: string = '#07080C';
const CARD: string = '#16181F';
const TEXT: string = '#FFFFFFFF';
const SECONDARY: string = '#99FFFFFF';
const MUTED: string = '#66FFFFFF';
const ACCENT: string = '#7C93FF';

@Entry
@Component
struct LyricSearchPage {
  @State artist: string = '';
  @State title: string = '';
  @State searching: boolean = false;
  @State loadingMore: boolean = false;
  @State results: MlLyricsInfo[] = [];
  @State message: string = '';
  @State pageCount: number = 1;
  @State curPage: number = 0;
  @State lrcOnly: boolean = false;
  @State hasSearched: boolean = false;

  @State trackTitle: string = '';
  @State trackArtist: string = '';
  @State trackCover: string = '';

  /** 当前歌曲已关联的本地歌词（不含标记为无歌词）。 */
  @State hasLocalLyrics: boolean = false;
  @State localSourceLabel: string = '';
  @State localFormatLabel: string = '';
  @State localSynced: boolean = false;
  @State localLineCount: number = 0;
  private localLines: LyricLine[] = [];

  @State previewVisible: boolean = false;
  @State previewLoading: boolean = false;
  @State previewError: string = '';
  @State previewLines: LyricLine[] = [];
  @State previewSynced: boolean = false;
  @State previewContent: string = '';
  @State previewFormat: string = '';
  @State previewTitleText: string = '';
  @State previewArtistText: string = '';
  @State previewDownloads: number = 0;
  @State previewStars: number = 0;
  @State previewIsLocal: boolean = false;
  @State applying: boolean = false;

  private trackId: string = '';
  private localContent: string = '';
  private previewInfo: MlLyricsInfo | null = null;
  private previewToken: number = 0;
  private searchToken: number = 0;

  aboutToAppear(): void {
    this.trackId = NavigationState.lyricSearchTrackId;
    this.artist = NavigationState.lyricSearchArtist;
    this.title = NavigationState.lyricSearchTitle;
    SystemBars.applyNowPlaying();
    void this.bootstrap();
  }

  /** 先展示本地歌词与上次搜索缓存；无缓存时再联网搜索。 */
  private async bootstrap(): Promise<void> {
    await this.loadTrack();
    await this.loadLocalLyrics();
    const restored: boolean = await this.restoreCachedResults();
    if (!restored && (this.title.length > 0 || this.artist.length > 0)) {
      await this.runSearch(0, false);
    }
  }

  private async restoreCachedResults(): Promise<boolean> {
    if (this.artist.trim().length === 0 && this.title.trim().length === 0) {
      return false;
    }
    try {
      const cached: LyricSearchCacheEntry | null =
        await LyricSearchCacheRepository.get(this.artist, this.title);
      if (cached === null) {
        return false;
      }
      this.results = cached.files;
      this.pageCount = cached.pageCount;
      this.curPage = cached.curPage;
      this.hasSearched = true;
      this.message = cached.files.length === 0 ? '没有找到匹配的歌词' : '';
      return true;
    } catch (_error) {
      return false;
    }
  }

  aboutToDisappear(): void {
    SystemBars.applyTheme();
  }

  onPageShow(): void {
    SystemBars.applyNowPlaying();
  }

  onPageHide(): void {
    SystemBars.applyTheme();
  }

  private async loadTrack(): Promise<void> {
    if (this.trackId.length === 0) {
      return;
    }
    const track: Track | null = await TrackRepository.getById(this.trackId);
    if (track !== null) {
      this.trackTitle = trackTitle(track);
      this.trackArtist = trackArtist(track);
      this.trackCover = track.coverPath;
    }
  }

  private async loadLocalLyrics(): Promise<void> {
    this.hasLocalLyrics = false;
    this.localContent = '';
    this.localLines = [];
    this.localSourceLabel = '';
    this.localFormatLabel = '';
    this.localSynced = false;
    this.localLineCount = 0;
    if (this.trackId.length === 0) {
      return;
    }
    const record: LyricRecord | null = await LyricRepository.get(this.trackId);
    if (record === null || record.source === 'none' || record.content.trim().length === 0) {
      return;
    }
    const document: LyricDocument = await LyricService.load(this.trackId);
    if (document.lines.length === 0) {
      return;
    }
    this.localContent = record.content;
    this.localLines = document.lines.slice(0);
    this.hasLocalLyrics = true;
    this.localSynced = document.synced;
    this.localLineCount = document.lines.length;
    this.localSourceLabel = LyricSearchPage.sourceLabel(record.source);
    this.localFormatLabel = document.synced ? '本地 LRC' : '本地 TXT';
  }

  private static sourceLabel(source: string): string {
    if (source === 'online') {
      return '已下载';
    }
    if (source === 'import') {
      return '已导入';
    }
    return '本地';
  }

  private resultCountText(): string {
    const online: number = this.visibleResults().length;
    const total: number = online + (this.hasLocalLyrics ? 1 : 0);
    if (total <= 0) {
      return '';
    }
    if (this.hasLocalLyrics) {
      return `共 ${total} 条（含本地）`;
    }
    return `共 ${online} 条`;
  }

  /** 歌词不对或纯伴奏：清除当前歌词并阻止后续自动搜索。 */
  private async markNoLyrics(): Promise<void> {
    if (this.trackId.length === 0) {
      promptAction.showToast({ message: '当前没有可标记的歌曲' });
      return;
    }
    try {
      await LyricService.markAsNone(this.trackId);
      await PlayerService.get().reloadLyrics(this.trackId);
      LyricEvents.notify(this.trackId);
      this.hasLocalLyrics = false;
      this.localContent = '';
      this.localLines = [];
      this.localLineCount = 0;
      promptAction.showToast({ message: '已标记为无歌词' });
      router.back();
    } catch (_error) {
      promptAction.showToast({ message: '操作失败' });
    }
  }

  private async runSearch(page: number, append: boolean): Promise<void> {
    if (this.artist.trim().length === 0 && this.title.trim().length === 0) {
      promptAction.showToast({ message: '请输入歌手或歌名' });
      return;
    }
    if (append && this.loadingMore) {
      return;
    }
    if (append) {
      this.loadingMore = true;
    } else {
      this.searchToken++;
      this.searching = true;
      this.hasSearched = true;
      this.message = '';
    }
    const token: number = this.searchToken;
    try {
      const result: MlSearchResult = await LyricSearchService.search(this.artist, this.title, page);
      if (token !== this.searchToken) {
        return;
      }
      if (append) {
        const merged: MlLyricsInfo[] = this.results.slice(0);
        for (const item of result.files) {
          let exists: boolean = false;
          for (const old of merged) {
            if (old.link === item.link) {
              exists = true;
              break;
            }
          }
          if (!exists) {
            merged.push(item);
          }
        }
        this.results = merged;
      } else {
        this.results = result.files;
      }
      this.pageCount = result.pageCount;
      this.curPage = result.curPage;
      if (this.results.length === 0) {
        this.message = result.message.length > 0 ? result.message : '没有找到匹配的歌词';
      } else {
        this.message = '';
      }
      // 把当前列表（含已加载更多）写入缓存，下次打开直接显示。
      void LyricSearchCacheRepository.save(this.artist, this.title, this.results,
        this.pageCount, this.curPage);
    } catch (error) {
      if (token !== this.searchToken) {
        return;
      }
      if (!append) {
        this.results = [];
      } else {
        promptAction.showToast({ message: '加载更多失败' });
      }
      this.message = `搜索失败：${error}`;
    } finally {
      if (token === this.searchToken) {
        this.searching = false;
        this.loadingMore = false;
      }
    }
  }

  private visibleResults(): MlLyricsInfo[] {
    if (!this.lrcOnly) {
      return this.results;
    }
    const filtered: MlLyricsInfo[] = [];
    for (const info of this.results) {
      if (LyricSearchService.isLrcLink(info)) {
        filtered.push(info);
      }
    }
    return filtered;
  }

  private async openPreview(info: MlLyricsInfo): Promise<void> {
    if (this.previewLoading || this.applying) {
      return;
    }
    this.previewIsLocal = false;
    this.previewInfo = info;
    this.previewTitleText = info.title.length > 0 ? info.title : '未知标题';
    this.previewArtistText = info.artist.length > 0 ? info.artist : '未知艺术家';
    this.previewFormat = LyricSearchService.formatLabel(info);
    this.previewDownloads = info.downloads;
    this.previewStars = info.rateCount > 0 ? Math.round(info.rate) : 0;
    this.previewLines = [];
    this.previewContent = '';
    this.previewSynced = false;
    this.previewError = '';
    this.previewLoading = true;
    this.previewVisible = true;
    this.previewToken++;
    const token: number = this.previewToken;
    const fetched: LyricContent | null = await LyricSearchService.fetchContent(info);
    if (token !== this.previewToken || !this.previewVisible) {
      return;
    }
    if (fetched === null) {
      this.previewError = '获取歌词失败，请检查网络后重试';
    } else {
      this.previewContent = fetched.content;
      this.previewLines = fetched.document.lines;
      this.previewSynced = fetched.document.synced;
    }
    this.previewLoading = false;
  }

  private openLocalPreview(): void {
    if (this.previewLoading || this.applying || !this.hasLocalLyrics) {
      return;
    }
    this.previewIsLocal = true;
    this.previewInfo = null;
    this.previewTitleText = this.trackTitle.length > 0 ? this.trackTitle : '当前歌词';
    this.previewArtistText = this.trackArtist.length > 0 ? this.trackArtist : '本地';
    this.previewFormat = this.localFormatLabel;
    this.previewDownloads = 0;
    this.previewStars = 0;
    this.previewError = '';
    this.previewLoading = false;
    this.previewContent = this.localContent;
    this.previewLines = this.localLines.slice(0);
    this.previewSynced = this.localSynced;
    this.previewVisible = true;
    this.previewToken++;
  }

  private closePreview(): void {
    if (this.applying) {
      return;
    }
    this.previewToken++;
    this.previewVisible = false;
    this.previewLoading = false;
    this.previewError = '';
    this.previewLines = [];
    this.previewContent = '';
    this.previewInfo = null;
    this.previewIsLocal = false;
  }

  private retryPreview(): void {
    const info: MlLyricsInfo | null = this.previewInfo;
    if (info !== null) {
      this.previewVisible = false;
      this.openPreview(info);
    }
  }

  private async applyPreview(): Promise<void> {
    if (this.applying || this.previewContent.length === 0 || this.trackId.length === 0) {
      return;
    }
    this.applying = true;
    const ok: boolean = await LyricSearchService.applyContent(this.trackId, this.previewContent);
    this.applying = false;
    if (ok) {
      promptAction.showToast({ message: '歌词已应用' });
      this.previewVisible = false;
      router.back();
    } else {
      promptAction.showToast({ message: '应用歌词失败' });
    }
  }

  private rateText(info: MlLyricsInfo): string {
    if (info.rateCount <= 0) {
      return '暂无评分';
    }
    return `${info.rate.toFixed(1)} (${info.rateCount})`;
  }

  private emptyTitle(): string {
    if (!this.hasSearched && !this.hasLocalLyrics) {
      return '输入歌手或歌名开始搜索';
    }
    if (this.lrcOnly && this.results.length > 0) {
      return '没有 LRC 格式的结果';
    }
    return this.message.length > 0 ? this.message : '没有找到歌词';
  }

  private emptySubtitle(): string {
    if (!this.hasSearched && !this.hasLocalLyrics) {
      return '会优先使用当前歌曲的歌手和歌名';
    }
    if (this.lrcOnly && this.results.length > 0) {
      return '可以切换为全部格式查看其他结果';
    }
    return '换个歌手或歌名再试试';
  }

  private hasAnyResultRow(): boolean {
    return this.hasLocalLyrics || this.visibleResults().length > 0;
  }

  @Builder
  chip(text: string, kind: string) {
    Text(text)
      .fontSize(10)
      .fontWeight(FontWeight.Medium)
      .fontColor(kind === 'recommend' ? '#0A0B10' :
        (kind === 'local' ? '#0A0B10' :
          (kind === 'format' ? '#B3D0FF' : '#B3FFFFFF')))
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      .borderRadius(9)
      .backgroundColor(kind === 'recommend' ? '#FFD86B' :
        (kind === 'local' ? '#8FE3C0' :
          (kind === 'format' ? '#1A7C93FF' : '#1FFFFFFF')))
  }

  @Builder
  ratingStars(info: MlLyricsInfo) {
    Row({ space: 1 }) {
      ForEach(STARS, (star: number) => {
        Image(star <= Math.round(info.rate) ? $r('app.media.ic_star') : $r('app.media.ic_star_border'))
          .width(11)
          .height(11)
          .fillColor(star <= Math.round(info.rate) ? '#FFD86B' : '#33FFFFFF')
          .draggable(false)
      }, (star: number) => `${star}`)
    }
  }

  @Builder
  topBar() {
    Row() {
      AppIcon({
        source: $r('app.media.ic_chevron_left'),
        iconSize: 26,
        color: TEXT,
        label: '返回',
        hitSize: 44,
        onTap: () => router.back()
      })
      Column({ space: 2 }) {
        Text('搜索歌词')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(TEXT)
        Text(this.hasAnyResultRow() ? `当前 ${this.visibleResults().length + (this.hasLocalLyrics ? 1 : 0)} 条结果` : '为当前歌曲匹配在线歌词')
          .fontSize(11)
          .fontColor(SECONDARY)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      AppIcon({
        source: $r('app.media.ic_refresh'),
        iconSize: 21,
        color: SECONDARY,
        label: '重新搜索',
        hitSize: 42,
        disabled: this.searching,
        onTap: () => this.runSearch(0, false)
      })
    }
    .width('100%')
    .padding({ left: 8, right: 12, top: 8, bottom: 8 })
  }

  @Builder
  trackCard() {
    Row({ space: 12 }) {
      CoverImage({ path: this.trackCover, coverSize: 52, radius: 10 })
      Column({ space: 3 }) {
        Text(this.trackTitle)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.trackArtist)
          .fontSize(12)
          .fontColor(SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text('当前歌曲')
        .fontSize(10)
        .fontColor('#B3D0FF')
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .borderRadius(9)
        .backgroundColor('#1A7C93FF')
    }
    .width('100%')
    .padding(12)
    .borderRadius(16)
    .backgroundColor(CARD)
  }

  @Builder
  searchForm() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Text('歌手')
          .width(34)
          .fontSize(12)
          .fontColor(SECONDARY)
        TextInput({ text: this.artist, placeholder: '搜索歌手' })
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor(TEXT)
          .placeholderColor(MUTED)
          .caretColor(ACCENT)
          .backgroundColor('#10FFFFFF')
          .borderRadius(10)
          .onChange((value: string) => {
            this.artist = value;
          })
          .onSubmit(() => this.runSearch(0, false))
      }
      .width('100%')

      Row({ space: 10 }) {
        Text('歌名')
          .width(34)
          .fontSize(12)
          .fontColor(SECONDARY)
        TextInput({ text: this.title, placeholder: '搜索歌名' })
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor(TEXT)
          .placeholderColor(MUTED)
          .caretColor(ACCENT)
          .backgroundColor('#10FFFFFF')
          .borderRadius(10)
          .onChange((value: string) => {
            this.title = value;
          })
          .onSubmit(() => this.runSearch(0, false))
      }
      .width('100%')

      Row({ space: 8 }) {
        Text(this.trackTitle.length > 0 ? '已自动带入当前歌曲信息，可修改' : '输入歌手或歌名后搜索')
          .fontSize(10)
          .fontColor(MUTED)
          .layoutWeight(1)
        Button('无歌词')
          .type(ButtonType.Capsule)
          .height(36)
          .fontSize(13)
          .fontColor(TEXT)
          .backgroundColor('#1AFFFFFF')
          .padding({ left: 16, right: 16 })
          .enabled(this.trackId.length > 0)
          .onClick(() => this.markNoLyrics())
        Button(this.searching ? '搜索中…' : '搜索')
          .type(ButtonType.Capsule)
          .height(36)
          .fontSize(13)
          .fontColor('#0A0B10')
          .backgroundColor(ACCENT)
          .padding({ left: 22, right: 22 })
          .enabled(!this.searching)
          .onClick(() => this.runSearch(0, false))
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .borderRadius(18)
    .backgroundColor(CARD)
  }

  @Builder
  resultsHeader() {
    Row() {
      Text(this.searching ? '正在搜索…' : this.resultCountText())
        .fontSize(12)
        .fontColor(SECONDARY)
      Blank()
      if (this.results.length > 0) {
        Text(this.lrcOnly ? '仅 LRC' : '全部格式')
          .fontSize(11)
          .fontColor(this.lrcOnly ? '#0A0B10' : SECONDARY)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .borderRadius(12)
          .backgroundColor(this.lrcOnly ? '#B3D0FF' : '#12FFFFFF')
          .onClick(() => {
            this.lrcOnly = !this.lrcOnly;
          })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 2, bottom: 4 })
  }

  @Builder
  localResultCard() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Column({ space: 5 }) {
          Row({ space: 6 }) {
            Text(this.trackTitle.length > 0 ? this.trackTitle : '当前歌词')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(TEXT)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            this.chip('当前', 'local')
            this.chip(this.localFormatLabel, 'format')
          }
          .width('100%')

          Text(this.trackArtist.length > 0 ? this.trackArtist : '本地歌词')
            .fontSize(12)
            .fontColor(SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Image($r('app.media.ic_lyrics'))
          .width(20)
          .height(20)
          .fillColor('#8FE3C0')
          .draggable(false)
      }
      .width('100%')

      Row({ space: 8 }) {
        Text(this.localSourceLabel)
          .fontSize(11)
          .fontColor('#8FE3C0')
        Text('·')
          .fontSize(11)
          .fontColor(MUTED)
        Text(this.localSynced ? '可同步滚动' : '纯文本')
          .fontSize(11)
          .fontColor(MUTED)
        Blank()
        Text(`${this.localLineCount} 行`)
          .fontSize(11)
          .fontColor(MUTED)
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor('#12261F')
    .border({ width: 1, color: '#338FE3C0' })
    .onClick(() => this.openLocalPreview())
  }

  @Builder
  resultCard(info: MlLyricsInfo, index: number) {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Column({ space: 5 }) {
          Row({ space: 6 }) {
            Text(info.title.length > 0 ? info.title : '未知标题')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(TEXT)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (index === 0) {
              this.chip('推荐', 'recommend')
            }
            this.chip(LyricSearchService.formatLabel(info), 'format')
            this.chip('在线', 'plain')
          }
          .width('100%')

          Text(`${info.artist.length > 0 ? info.artist : '未知艺术家'}${info.album.length > 0 ? ' · ' + info.album : ''}`)
            .fontSize(12)
            .fontColor(SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Image($r('app.media.ic_file_download'))
          .width(18)
          .height(18)
          .fillColor(MUTED)
          .draggable(false)
      }
      .width('100%')

      Row({ space: 8 }) {
        this.ratingStars(info)
        Text(this.rateText(info))
          .fontSize(11)
          .fontColor(MUTED)
        Blank()
        Text(`${info.downloads} 次下载`)
          .fontSize(11)
          .fontColor(MUTED)
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor(CARD)
    .onClick(() => this.openPreview(info))
  }

  @Builder
  listFooter() {
    Row({ space: 8 }) {
      if (this.loadingMore) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(SECONDARY)
      }
      Text(this.loadingMore ? '正在加载…' : '加载更多')
        .fontSize(12)
        .fontColor(SECONDARY)
    }
    .width('100%')
    .height(46)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      if (!this.loadingMore && this.curPage + 1 < this.pageCount) {
        this.runSearch(this.curPage + 1, true);
      }
    })
  }

  @Builder
  loadingView() {
    Column({ space: 14 }) {
      LoadingProgress()
        .width(38)
        .height(38)
        .color(SECONDARY)
      Text('正在搜索歌词')
        .fontSize(13)
        .fontColor(SECONDARY)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  emptyView() {
    Column({ space: 16 }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle()
          .width(80)
          .height(80)
          .fill('#12FFFFFF')
        Image($r('app.media.ic_search'))
          .width(34)
          .height(34)
          .fillColor(SECONDARY)
          .draggable(false)
      }
      Text(this.emptyTitle())
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(TEXT)
      Text(this.emptySubtitle())
        .fontSize(12)
        .fontColor(SECONDARY)
      if (this.lrcOnly && this.results.length > 0) {
        Button('显示全部格式')
          .height(34)
          .fontSize(12)
          .fontColor('#0A0B10')
          .backgroundColor('#B3D0FF')
          .borderRadius(17)
          .padding({ left: 18, right: 18 })
          .onClick(() => {
            this.lrcOnly = false;
          })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  previewPanel() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#A6000000')
        .onClick(() => this.closePreview())

      Column({ space: 12 }) {
        Row()
          .width(36)
          .height(4)
          .borderRadius(2)
          .backgroundColor('#33FFFFFF')

        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text(this.previewTitleText)
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(TEXT)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text(this.previewArtistText)
              .fontSize(12)
              .fontColor(SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          AppIcon({
            source: $r('app.media.ic_close'),
            iconSize: 22,
            color: SECONDARY,
            label: '关闭',
            hitSize: 40,
            onTap: () => this.closePreview()
          })
        }
        .width('100%')

        Row({ space: 8 }) {
          if (this.previewIsLocal) {
            this.chip('当前', 'local')
          }
          this.chip(this.previewFormat, 'format')
          this.chip(this.previewSynced ? '可同步滚动' : '纯文本', 'plain')
          Blank()
          if (!this.previewIsLocal) {
            this.ratingStarsForPreview()
            Text(`${this.previewDownloads} 次下载`)
              .fontSize(11)
              .fontColor(MUTED)
          } else {
            Text(this.localSourceLabel)
              .fontSize(11)
              .fontColor('#8FE3C0')
          }
        }
        .width('100%')

        if (this.previewLoading) {
          Column({ space: 12 }) {
            LoadingProgress()
              .width(34)
              .height(34)
              .color(SECONDARY)
            Text('正在获取歌词…')
              .fontSize(12)
              .fontColor(SECONDARY)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.previewError.length > 0) {
          Column({ space: 14 }) {
            Text(this.previewError)
              .fontSize(13)
              .fontColor(SECONDARY)
              .textAlign(TextAlign.Center)
            Button('重试')
              .height(34)
              .fontSize(12)
              .fontColor(TEXT)
              .backgroundColor('#1AFFFFFF')
              .borderRadius(17)
              .padding({ left: 18, right: 18 })
              .onClick(() => this.retryPreview())
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(this.previewLines.slice(0, 80), (line: LyricLine, index: number) => {
              ListItem() {
                Row({ space: 10 }) {
                  if (this.previewSynced) {
                    Text(Format.duration(line.timeMs))
                      .fontSize(10)
                      .fontColor(MUTED)
                      .width(38)
                      .textAlign(TextAlign.End)
                  }
                  Column({ space: 2 }) {
                    Text(line.text)
                      .fontSize(14)
                      .fontColor('#E6FFFFFF')
                      .width('100%')
                    if (line.translation.length > 0) {
                      Text(line.translation)
                        .fontSize(12)
                        .fontColor('#80FFFFFF')
                        .width('100%')
                    }
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .padding({ top: 5, bottom: 5 })
              }
            }, (line: LyricLine, index: number) => `${index}_${line.timeMs}`)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)

          if (this.previewIsLocal) {
            Button('关闭')
              .width('100%')
              .height(42)
              .fontSize(14)
              .fontColor(TEXT)
              .backgroundColor('#1AFFFFFF')
              .borderRadius(21)
              .onClick(() => this.closePreview())
          } else {
            Row({ space: 10 }) {
              Button('取消')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontColor(TEXT)
                .backgroundColor('#1AFFFFFF')
                .borderRadius(21)
                .enabled(!this.applying)
                .onClick(() => this.closePreview())
              Button(this.applying ? '正在应用…' : '使用此歌词')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontColor('#0A0B10')
                .backgroundColor(ACCENT)
                .borderRadius(21)
                .enabled(!this.applying && this.previewContent.length > 0)
                .onClick(() => this.applyPreview())
            }
            .width('100%')
          }
        }
      }
      .width('100%')
      .height('72%')
      .padding({ left: 20, right: 20, top: 10, bottom: 20 })
      .borderRadius({ topLeft: 24, topRight: 24 })
      .backgroundColor(CARD)
      .clip(true)
    }
    .width('100%')
    .height('100%')
    .transition(TransitionEffect.OPACITY.animation({ duration: 180 }))
  }

  @Builder
  ratingStarsForPreview() {
    Row({ space: 1 }) {
      ForEach(STARS, (star: number) => {
        Image(star <= this.previewStars ? $r('app.media.ic_star') : $r('app.media.ic_star_border'))
          .width(11)
          .height(11)
          .fillColor(star <= this.previewStars ? '#FFD86B' : '#33FFFFFF')
          .draggable(false)
      }, (star: number) => `${star}`)
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.topBar()
        Column({ space: 10 }) {
          if (this.trackTitle.length > 0) {
            this.trackCard()
          }
          this.searchForm()
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 8 })

        this.resultsHeader()

        if (this.searching && this.results.length === 0 && !this.hasLocalLyrics) {
          this.loadingView()
        } else if (!this.hasAnyResultRow()) {
          this.emptyView()
        } else {
          List({ space: 10 }) {
            if (this.hasLocalLyrics) {
              ListItem() {
                this.localResultCard()
              }
            }
            ForEach(this.visibleResults(), (info: MlLyricsInfo, index: number) => {
              ListItem() {
                this.resultCard(info, index)
              }
            }, (info: MlLyricsInfo) => info.link)
            if (this.curPage + 1 < this.pageCount) {
              ListItem() {
                this.listFooter()
              }
            }
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 16, right: 16, bottom: 12 })
          .scrollBar(BarState.Off)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(BG)

      if (this.previewVisible) {
        this.previewPanel()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(BG)
  }
}
