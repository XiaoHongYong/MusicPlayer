import { promptAction, router, window } from '@kit.ArkUI';
import { ApplicationStateChangeCallback } from '@kit.AbilityKit';
import { AppContext } from '../common/AppContext';
import { AppSettings, NowPlayingActionMode } from '../common/AppSettings';
import { Format } from '../common/Format';
import { HOME_TAB_LIBRARY, NavigationState } from '../common/NavigationState';
import { SystemBars } from '../common/SystemBars';
import { CoverPalette, PlayerListener, PlayerSnapshot, PlayerStatus, RepeatMode } from '../model/PlayerTypes';
import { trackAlbum, trackArtist, trackTitle } from '../model/Track';
import { PlayerService } from '../service/PlayerService';
import { CoverService } from '../service/CoverService';
import { LyricsPanel } from '../components/LyricsPanel';
import { QueuePanel } from '../components/QueuePanel';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { AppIcon } from '../components/Icons';

/** 封面 / 歌词 / 播放队列 三页循环。 */
const CONTENT_COVER: number = 0;
const CONTENT_LYRICS: number = 1;
const CONTENT_QUEUE: number = 2;
const CONTENT_PAGE_COUNT: number = 3;

class PlayerAppStateCallback extends ApplicationStateChangeCallback {
  onForeground: () => void = () => {};
  onBackground: () => void = () => {};

  onApplicationForeground(): void {
    this.onForeground();
  }

  onApplicationBackground(): void {
    this.onBackground();
  }
}

@Entry
@Component
struct NowPlaying {
  @State snapshot: PlayerSnapshot = PlayerService.get().snapshot();
  @State palette: CoverPalette = CoverPalette.defaults();
  @State coverSize: number = 270;
  @State coverOpacity: number = 1.0;
  @State bgOpacity: number = 1.0;
  @State displayCoverPath: string = '';
  @State glow: number = 0.45;
  @State contentPage: number = CONTENT_LYRICS;
  @State dragging: boolean = false;
  @State dragValue: number = 0;
  @State lyricsReloadToken: number = 0;
  @State menuOpen: boolean = false;
  @State bottomShift: number = 0;
  @State showTrackInfo: boolean = false;
  @State actionMode: NowPlayingActionMode = 'like';
  private readonly menuPage: SideMenuPage = 'nowPlaying';
  private readonly contentSwiper: SwiperController = new SwiperController();
  /** 长按切换模式后短时间内忽略点击，避免松手误触。 */
  private actionModeToggleAt: number = 0;

  private listener: PlayerListener = (snapshot: PlayerSnapshot) => {
    this.onSnapshot(snapshot);
  };
  private glowTimer: number = -1;
  private lastTrackId: string = '';
  private pageVisible: boolean = true;
  private appForeground: boolean = true;
  private appStateCallback: PlayerAppStateCallback = new PlayerAppStateCallback();

  aboutToAppear(): void {
    PlayerService.get().subscribe(this.listener);
    const initial: PlayerSnapshot = PlayerService.get().snapshot();
    this.snapshot = initial;
    this.lastTrackId = initial.track === null ? '' : initial.track.id;
    this.displayCoverPath = initial.track === null ? '' : initial.track.coverPath;
    void this.transitionToTrack();
    this.updateAnimationState();
    this.appStateCallback.onForeground = () => {
      this.appForeground = true;
      this.updateAnimationState();
    };
    this.appStateCallback.onBackground = () => {
      this.appForeground = false;
      this.stopAnimations();
    };
    AppContext.get().getApplicationContext().on('applicationStateChange', this.appStateCallback);
    this.applyNowPlayingBars();
    this.updateBottomShift();
    void this.reloadVisualPrefs();
  }

  private async reloadVisualPrefs(): Promise<void> {
    this.actionMode = await AppSettings.nowPlayingActionMode();
    this.updateAnimationState();
  }

  private toggleActionMode(): void {
    this.actionModeToggleAt = Date.now();
    const next: NowPlayingActionMode = this.actionMode === 'like' ? 'rating' : 'like';
    this.actionMode = next;
    void AppSettings.setNowPlayingActionMode(next);
    promptAction.showToast({
      message: next === 'like' ? '已切换为收藏' : '已切换为评分'
    });
  }

  private shouldIgnoreActionTap(): boolean {
    return Date.now() - this.actionModeToggleAt < 450;
  }

  aboutToDisappear(): void {
    PlayerService.get().unsubscribe(this.listener);
    this.stopAnimations();
    AppContext.get().getApplicationContext().off('applicationStateChange', this.appStateCallback);
    SystemBars.applyTheme();
  }

  onPageShow(): void {
    this.pageVisible = true;
    this.lyricsReloadToken++;
    void this.reloadVisualPrefs();
    this.applyNowPlayingBars();
    this.updateBottomShift();
  }

  onPageHide(): void {
    this.pageVisible = false;
    this.stopAnimations();
    SystemBars.applyTheme();
  }

  /**
   * 手势导航时把底部播控内容下移到导航条区域，只给底部手势条留出小间距；三键导航则不下移。
   */
  private async updateBottomShift(): Promise<void> {
    try {
      const win: window.Window = await window.getLastWindow(AppContext.get());
      const bottomPx: number = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).bottomRect.height;
      const indicatorPx: number =
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
      const gesturePx: number =
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM_GESTURE).bottomRect.height;
      const reservedPx: number = Math.max(bottomPx, indicatorPx, gesturePx);
      const reservedVp: number = px2vp(reservedPx);
      const hasGestureBar: boolean = indicatorPx > 0 || gesturePx > 0;
      this.bottomShift = hasGestureBar ? Math.max(0, reservedVp - 8) - 5 : 0;
    } catch (error) {
      this.bottomShift = 0;
    }
  }

  private updateAnimationState(): void {
    if (this.snapshot.status === PlayerStatus.PLAYING && this.pageVisible && this.appForeground) {
      this.startAnimations();
    } else {
      this.stopAnimations();
    }
  }

  private onSnapshot(snapshot: PlayerSnapshot): void {
    const trackChanged: boolean = snapshot.track !== null && snapshot.track.id !== this.lastTrackId;
    const cleared: boolean = snapshot.track === null && this.lastTrackId.length > 0;
    const coverChanged: boolean = snapshot.track !== null &&
      snapshot.track.id === this.lastTrackId &&
      snapshot.track.coverPath !== this.displayCoverPath;
    this.snapshot = snapshot;
    if (trackChanged || cleared) {
      this.lastTrackId = snapshot.track === null ? '' : snapshot.track.id;
      void this.transitionToTrack();
    } else if (coverChanged) {
      // 同曲后补封面（在线下载）时也淡入刷新。
      void this.transitionToTrack();
    }
    this.updateAnimationState();
  }

  /** 切歌时封面淡出再淡入，并平滑切换主色背景。 */
  private async transitionToTrack(): Promise<void> {
    const track = this.snapshot.track;
    if (track === null) {
      animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
        this.coverOpacity = 0.2;
        this.bgOpacity = 0.55;
      });
      this.palette = CoverPalette.defaults();
      this.displayCoverPath = '';
      this.applyNowPlayingBars();
      animateTo({ duration: 280, curve: Curve.EaseInOut }, () => {
        this.coverOpacity = 1;
        this.bgOpacity = 1;
      });
      return;
    }
    const coverPath: string = track.coverPath;
    const trackId: string = track.id;
    const fadeOutMs: number = 180;
    const fadeInMs: number = 320;
    animateTo({ duration: fadeOutMs, curve: Curve.EaseOut }, () => {
      this.coverOpacity = 0.25;
      this.bgOpacity = 0.62;
    });
    await new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), fadeOutMs);
    });
    if (this.snapshot.track === null || this.snapshot.track.id !== trackId) {
      return;
    }
    const palette: CoverPalette = await CoverService.palette(coverPath);
    if (this.snapshot.track === null || this.snapshot.track.id !== trackId) {
      return;
    }
    this.displayCoverPath = coverPath;
    this.palette = palette;
    this.applyNowPlayingBars();
    animateTo({ duration: fadeInMs, curve: Curve.EaseInOut }, () => {
      this.coverOpacity = 1;
      this.bgOpacity = 1;
    });
  }

  private startAnimations(): void {
    if (this.glowTimer === -1) {
      this.glowTimer = setInterval(() => {
        animateTo({ duration: 5000, curve: Curve.EaseInOut }, () => {
          this.glow = this.glow > 0.5 ? 0.4 : 0.65;
        });
      }, 6000);
    }
  }

  private stopAnimations(): void {
    if (this.glowTimer !== -1) {
      clearInterval(this.glowTimer);
      this.glowTimer = -1;
    }
  }

  private repeatLabel(): string {
    switch (this.snapshot.repeatMode) {
      case RepeatMode.ONE:
        return '单曲循环';
      case RepeatMode.OFF:
        return '顺序播放';
      default:
        return '列表循环';
    }
  }

  private repeatSource(): Resource {
    switch (this.snapshot.repeatMode) {
      case RepeatMode.ONE:
        return $r('app.media.ic_repeat_one');
      case RepeatMode.OFF:
        return $r('app.media.ic_order');
      default:
        return $r('app.media.ic_repeat');
    }
  }

  private cycleContentPage(): void {
    const next: number = (this.contentPage + 1) % CONTENT_PAGE_COUNT;
    this.contentPage = next;
    this.contentSwiper.changeIndex(next, true);
  }

  private contentPageLabel(): string {
    if (this.contentPage === CONTENT_COVER) {
      return '封面';
    }
    if (this.contentPage === CONTENT_QUEUE) {
      return '播放队列';
    }
    return '歌词';
  }

  private nextContentPageLabel(): string {
    const next: number = (this.contentPage + 1) % CONTENT_PAGE_COUNT;
    if (next === CONTENT_COVER) {
      return '显示封面';
    }
    if (next === CONTENT_QUEUE) {
      return '显示播放队列';
    }
    return '显示歌词';
  }

  private openLibrary(): void {
    NavigationState.openHomeTab(HOME_TAB_LIBRARY);
    router.pushUrl({ url: 'pages/Index' });
  }

  /** 氛围光主色：封面下/控制区背后的可见主题色。 */
  private glowColor(): string {
    return this.palette.primary;
  }

  private bottomColor(): string {
    return this.palette.secondary;
  }

  /** 状态栏 / 窗口 SafeArea 跟随当前氛围色。 */
  private statusBarColor(): string {
    return CoverService.darken(this.glowColor(), 0.42);
  }

  private applyNowPlayingBars(): void {
    void SystemBars.applyNowPlaying(this.statusBarColor(), this.bottomColor());
  }

  @Builder
  backgroundView() {
    // 整页一条连续氛围渐变（参考：中段主色可见，底部再收暗），控制区不再盖硬色块。
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: [
            [CoverService.darken(this.glowColor(), 0.42), 0.0],
            [CoverService.darken(this.glowColor(), 0.18), 0.28],
            [this.glowColor(), 0.52],
            [CoverService.darken(this.glowColor(), 0.12), 0.72],
            [CoverService.darken(this.glowColor(), 0.32), 0.88],
            [this.bottomColor(), 1.0]
          ]
        })
        .opacity(this.bgOpacity)
    }
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  topBar() {
    Row() {
      AppIcon({
        source: $r('app.media.ic_menu'),
        iconSize: 26,
        color: '#E6FFFFFF',
        label: '打开菜单',
        hitSize: 44,
        onTap: () => {
          this.menuOpen = true;
        }
      })
      Column({ space: 2 }) {
        Text(this.contentPageLabel())
          .fontSize(11)
          .fontColor('#80FFFFFF')
        Text(this.snapshot.track === null ? '' : trackAlbum(this.snapshot.track))
          .fontSize(13)
          .fontColor('#E6FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .onClick(() => this.cycleContentPage())
      .accessibilityText(this.nextContentPageLabel())
      AppIcon({
        source: $r('app.media.ic_library_music'),
        iconSize: 28,
        color: '#E6FFFFFF',
        label: '音乐库',
        hitSize: 48,
        onTap: () => this.openLibrary()
      })
    }
    .width('100%')
    .height(48)
    .padding({ left: 11, right: 11 })
  }

  @Builder
  coverArt() {
    if (this.displayCoverPath.length > 0 ||
      (this.snapshot.track !== null && this.snapshot.track.coverPath.length > 0)) {
      Image(`file://${this.displayCoverPath.length > 0 ? this.displayCoverPath :
        (this.snapshot.track === null ? '' : this.snapshot.track.coverPath)}`)
        .width('100%')
        .aspectRatio(1)
        .objectFit(ImageFit.Cover)
        .draggable(false)
    } else {
      Column() {
        Image($r('app.media.ic_album'))
          .width(72)
          .height(72)
          .fillColor('#E6FFFFFF')
          .draggable(false)
      }
      .width('100%')
      .aspectRatio(1)
      .justifyContent(FlexAlign.Center)
      .linearGradient({
        angle: 145,
        colors: [['#5C6478', 0.0], ['#2A2E3A', 1.0]]
      })
    }
  }

  @Builder
  coverView() {
    // 封面在空白区垂直居中；上下柔边用 Column 钉在封面边缘（不用 align，避免跑到中心）。
    Stack({ alignContent: Alignment.Center }) {
      Stack() {
        this.coverArt()
        Column() {
          Column()
            .width('100%')
            .height(Math.max(40, this.coverSize * 0.18))
            .linearGradient({
              angle: 180,
              colors: [
                [CoverService.withAlpha(CoverService.darken(this.glowColor(), 0.22), 0.65), 0.0],
                [CoverService.withAlpha(this.glowColor(), 0.22), 0.50],
                ['#00000000', 1.0]
              ]
            })
          Blank()
            .layoutWeight(1)
          Column()
            .width('100%')
            .height(Math.max(64, this.coverSize * 0.32))
            .linearGradient({
              angle: 180,
              colors: [
                ['#00000000', 0.0],
                [CoverService.withAlpha(this.glowColor(), 0.16), 0.38],
                [CoverService.withAlpha(this.glowColor(), 0.48), 0.68],
                [CoverService.withAlpha(this.glowColor(), 0.90), 1.0]
              ]
            })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .aspectRatio(1)
      .opacity(this.coverOpacity)
      .onClick(() => {
        this.showTrackInfo = true;
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent)
  }

  @Builder
  lyricView() {
    Column() {
      LyricsPanel({
        trackId: this.snapshot.track === null ? '' : this.snapshot.track.id,
        playPosition: this.snapshot.position,
        reloadToken: this.lyricsReloadToken,
        accentColor: this.palette.accent,
        onSeek: (positionMs: number) => {
          PlayerService.get().seek(positionMs);
        }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent)
    .transition(TransitionEffect.OPACITY.animation({ duration: 220 }))
  }

  @Builder
  queueView() {
    Column() {
      QueuePanel({
        accentColor: this.palette.accent,
        dark: true,
        showHeader: true
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent)
    .transition(TransitionEffect.OPACITY.animation({ duration: 220 }))
  }

  @Builder
  ratingStars() {
    // 每颗星各自 Exclusive(长按切换 / 点击评分)，避免父级 LongPress 吞掉点击。
    Row({ space: 2 }) {
      ForEach([1, 2, 3, 4, 5], (star: number) => {
        Stack({ alignContent: Alignment.Center }) {
          Image(star <= this.snapshot.rating ? $r('app.media.ic_star') : $r('app.media.ic_star_border'))
            .width(16)
            .height(16)
            .objectFit(ImageFit.Contain)
            .fillColor(star <= this.snapshot.rating ? '#FFD54F' : '#66FFFFFF')
            .draggable(false)
        }
        .width(26)
        .height(48)
        .gesture(
          GestureGroup(GestureMode.Exclusive,
            LongPressGesture({ repeat: false })
              .onAction(() => this.toggleActionMode()),
            TapGesture()
              .onAction(() => {
                if (this.shouldIgnoreActionTap()) {
                  return;
                }
                const next = this.snapshot.rating === star ? 0 : star;
                PlayerService.get().setRating(next).catch(() => {});
              })
          )
        )
        .accessibilityText(`评分 ${star} 星，长按切换为收藏`)
      }, (star: number) => `${star}`)
    }
  }

  @Builder
  actionControl() {
    if (this.actionMode === 'rating') {
      Row() {
        this.ratingStars()
      }
      .height(48)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
    } else {
      Stack({ alignContent: Alignment.Center }) {
        Image(this.snapshot.favorite ? $r('app.media.ic_favorite') : $r('app.media.ic_favorite_border'))
          .width(28)
          .height(28)
          .objectFit(ImageFit.Contain)
          .fillColor(this.snapshot.favorite ? '#FF6B8A' : '#E6FFFFFF')
          .draggable(false)
      }
      .width(48)
      .height(48)
      .gesture(
        GestureGroup(GestureMode.Exclusive,
          LongPressGesture({ repeat: false })
            .onAction(() => this.toggleActionMode()),
          TapGesture()
            .onAction(() => {
              if (this.shouldIgnoreActionTap()) {
                return;
              }
              PlayerService.get().toggleFavorite().catch(() => {});
            })
        )
      )
      .accessibilityText(this.snapshot.favorite ? '取消收藏，长按切换为评分' : '收藏，长按切换为评分')
    }
  }

  @Builder
  infoView() {
    Row({ space: 12 }) {
      Column({ space: 5 }) {
        Text(this.snapshot.track === null ? '未在播放' : trackTitle(this.snapshot.track))
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.snapshot.track === null ? '' : trackArtist(this.snapshot.track))
          .fontSize(14)
          .fontColor('#B3FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (this.snapshot.track !== null && this.snapshot.track.album.length > 0) {
          Text(trackAlbum(this.snapshot.track))
            .fontSize(12)
            .fontColor('#80FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      this.actionControl()
    }
    .width('100%')
    .padding({ left: 19, right: 19, top: 10, bottom: 6 })
  }

  @Builder
  trackInfoSheet() {
    if (this.showTrackInfo && this.snapshot.track !== null) {
      Column() {
        Column({ space: 10 }) {
          Text('歌曲信息')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFFFF')
            .width('100%')
          Text(`标题：${trackTitle(this.snapshot.track)}`)
            .fontSize(13)
            .fontColor('#E6FFFFFF')
            .width('100%')
          Text(`艺术家：${trackArtist(this.snapshot.track)}`)
            .fontSize(13)
            .fontColor('#E6FFFFFF')
            .width('100%')
          Text(`专辑：${trackAlbum(this.snapshot.track)}`)
            .fontSize(13)
            .fontColor('#E6FFFFFF')
            .width('100%')
          Text(`时长：${Format.duration(this.snapshot.track.duration)}`)
            .fontSize(13)
            .fontColor('#E6FFFFFF')
            .width('100%')
          Text(`评分：${this.snapshot.track.rating} 星`)
            .fontSize(13)
            .fontColor('#E6FFFFFF')
            .width('100%')
          Text(`播放次数：${this.snapshot.track.playCount}`)
            .fontSize(13)
            .fontColor('#E6FFFFFF')
            .width('100%')
          Text(`大小：${this.snapshot.track.fileSize > 0 ?
            `${(this.snapshot.track.fileSize / 1048576).toFixed(1)} MB` : '未知'}`)
            .fontSize(13)
            .fontColor('#E6FFFFFF')
            .width('100%')
          Text(`路径：${this.snapshot.track.filePath.length > 0 ?
            this.snapshot.track.filePath : this.snapshot.track.sourceUri}`)
            .fontSize(12)
            .fontColor('#99FFFFFF')
            .width('100%')
          Button('关闭')
            .width('100%')
            .backgroundColor('#33FFFFFF')
            .fontColor('#FFFFFFFF')
            .onClick(() => {
              this.showTrackInfo = false;
            })
        }
        .width('100%')
        .padding(20)
        .backgroundColor('#E6101218')
        .borderRadius(16)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .padding(24)
      .backgroundColor('#99000000')
      .onClick(() => {
        this.showTrackInfo = false;
      })
    }
  }

  @Builder
  progressView() {
    Column({ space: 2 }) {
      Slider({
        value: this.dragging ? this.dragValue : this.snapshot.position,
        min: 0,
        max: Math.max(this.snapshot.duration, 1),
        style: SliderStyle.OutSet
      })
        .selectedColor('#FFFFFFFF')
        .trackColor('#33FFFFFF')
        .blockColor('#FFFFFFFF')
        .trackThickness(3)
        .onChange((value: number, mode: SliderChangeMode) => {
          if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
            this.dragging = true;
            this.dragValue = value;
          } else if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.dragging = false;
            PlayerService.get().seek(value);
          }
        })
      Row() {
        Text(Format.duration(this.dragging ? this.dragValue : this.snapshot.position))
          .fontSize(11)
          .fontColor('#B3FFFFFF')
        Blank()
        Text(Format.duration(this.snapshot.duration))
          .fontSize(11)
          .fontColor('#B3FFFFFF')
      }
      .width('100%')
      .padding({ left: 4, right: 4 })
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
  }

  @Builder
  previousButton() {
    AppIcon({
      source: $r('app.media.ic_skip_previous'),
      iconSize: 34,
      color: '#E6FFFFFF',
      label: '上一首',
      hitSize: 56,
      onTap: () => {
        PlayerService.get().previous().catch(() => {});
      }
    })
  }

  @Builder
  nextButton() {
    AppIcon({
      source: $r('app.media.ic_skip_next'),
      iconSize: 34,
      color: '#E6FFFFFF',
      label: '下一首',
      hitSize: 56,
      onTap: () => {
        PlayerService.get().next().catch(() => {});
      }
    })
  }

  @Builder
  playButton() {
    Stack({ alignContent: Alignment.Center }) {
      Circle()
        .width(60)
        .height(60)
        .fill('#F5FFFFFF')
      AppIcon({
        source: this.snapshot.status === PlayerStatus.PLAYING ?
          $r('app.media.ic_pause') : $r('app.media.ic_play'),
        iconSize: 40,
        color: '#17181C',
        label: this.snapshot.status === PlayerStatus.PLAYING ? '暂停' : '播放',
        hitSize: 60,
        onTap: () => {
          PlayerService.get().toggle().catch(() => {});
        }
      })
    }
    .width(60)
    .height(60)
  }

  @Builder
  controlsView() {
    Row() {
      AppIcon({
        source: $r('app.media.ic_shuffle'),
        iconSize: 28,
        color: this.snapshot.shuffle ? '#FFFFFFFF' : '#66FFFFFF',
        label: this.snapshot.shuffle ? '关闭随机播放' : '开启随机播放',
        hitSize: 50,
        onTap: () => {
          PlayerService.get().toggleShuffle();
        }
      })
      this.previousButton()
      this.playButton()
      this.nextButton()
      AppIcon({
        source: this.repeatSource(),
        iconSize: 28,
        color: this.snapshot.repeatMode === RepeatMode.OFF ? '#66FFFFFF' : '#FFFFFFFF',
        label: `循环模式：${this.repeatLabel()}`,
        hitSize: 50,
        onTap: () => {
          PlayerService.get().cycleRepeatMode();
        }
      })
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 16, right: 16, top: 6, bottom: this.bottomShift > 0 ? 8 : 18 })
  }

  /** 歌曲信息 + 进度 + 播控：透明底，直接落在整页氛围渐变上。 */
  @Builder
  controlArea() {
    Column() {
      this.infoView()
      Column() {
        Column() {
          this.progressView()
          this.controlsView()
        }
        .width('100%')
        .offset({ y: this.bottomShift })
      }
      .width('100%')
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    }
    .width('100%')
    .backgroundColor(Color.Transparent)
  }

  build() {
    Stack() {
      this.backgroundView()
      Column() {
        // 顶栏在上，封面从其下方开始全宽铺开。
        this.topBar()
        Swiper(this.contentSwiper) {
          this.coverView()
          this.lyricView()
          this.queueView()
        }
        .index(this.contentPage)
        .width('100%')
        .layoutWeight(1)
        .indicator(false)
        .loop(true)
        .backgroundColor(Color.Transparent)
        .onChange((index: number) => {
          this.contentPage = index;
        })
        .onAreaChange((_oldValue: Area, newValue: Area) => {
          const width: number = Number(newValue.width);
          const height: number = Number(newValue.height);
          const target: number = Math.max(120, Math.min(width, height));
          if (Math.abs(target - this.coverSize) > 1) {
            this.coverSize = target;
          }
        })

        this.controlArea()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Transparent)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])

      this.trackInfoSheet()

      AppSideMenu({
        open: $menuOpen,
        current: this.menuPage
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.bottomColor())
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
