import { router, window } from '@kit.ArkUI';
import { ApplicationStateChangeCallback } from '@kit.AbilityKit';
import { AppContext } from '../common/AppContext';
import { Format } from '../common/Format';
import { SystemBars } from '../common/SystemBars';
import { CoverPalette, PlayerListener, PlayerSnapshot, PlayerStatus, RepeatMode } from '../model/PlayerTypes';
import { trackAlbum, trackArtist, trackTitle } from '../model/Track';
import { PlayerService } from '../service/PlayerService';
import { CoverService } from '../service/CoverService';
import { CoverImage } from '../components/CoverImage';
import { LyricsPanel } from '../components/LyricsPanel';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { AppIcon, HeartIcon, QueueIcon } from '../components/Icons';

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
  @State coverScale: number = 1.0;
  @State coverSize: number = 270;
  @State glow: number = 0.45;
  @State showLyrics: boolean = true;
  @State dragging: boolean = false;
  @State dragValue: number = 0;
  @State lyricsReloadToken: number = 0;
  @State menuOpen: boolean = false;
  @State bottomShift: number = 0;
  private readonly menuPage: SideMenuPage = 'nowPlaying';
  private readonly contentSwiper: SwiperController = new SwiperController();

  private listener: PlayerListener = (snapshot: PlayerSnapshot) => {
    this.onSnapshot(snapshot);
  };
  private breathTimer: number = -1;
  private glowTimer: number = -1;
  private lastTrackId: string = '';
  private pageVisible: boolean = true;
  private appForeground: boolean = true;
  private appStateCallback: PlayerAppStateCallback = new PlayerAppStateCallback();

  aboutToAppear(): void {
    PlayerService.get().subscribe(this.listener);
    this.onSnapshot(PlayerService.get().snapshot());
    this.appStateCallback.onForeground = () => {
      this.appForeground = true;
      this.updateAnimationState();
    };
    this.appStateCallback.onBackground = () => {
      this.appForeground = false;
      this.stopAnimations();
    };
    AppContext.get().getApplicationContext().on('applicationStateChange', this.appStateCallback);
    SystemBars.applyNowPlaying();
    this.updateBottomShift();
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
    this.updateAnimationState();
    SystemBars.applyNowPlaying();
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
    this.snapshot = snapshot;
    if (trackChanged) {
      this.lastTrackId = snapshot.track === null ? '' : snapshot.track.id;
      this.loadPalette();
    }
    this.updateAnimationState();
  }

  private async loadPalette(): Promise<void> {
    const track = this.snapshot.track;
    if (track === null) {
      this.palette = CoverPalette.defaults();
      return;
    }
    const coverPath: string = track.coverPath;
    const palette: CoverPalette = await CoverService.palette(coverPath);
    const current = this.snapshot.track;
    if (current !== null && current.coverPath === coverPath) {
      this.palette = palette;
    }
  }

  private startAnimations(): void {
    if (this.breathTimer === -1) {
      this.breathTimer = setInterval(() => {
        animateTo({ duration: 3800, curve: Curve.EaseInOut }, () => {
          this.coverScale = this.coverScale > 1.01 ? 1.0 : 1.025;
        });
      }, 4200);
    }
    if (this.glowTimer === -1) {
      this.glowTimer = setInterval(() => {
        animateTo({ duration: 5000, curve: Curve.EaseInOut }, () => {
          this.glow = this.glow > 0.5 ? 0.4 : 0.65;
        });
      }, 6000);
    }
  }

  private stopAnimations(): void {
    if (this.breathTimer !== -1) {
      clearInterval(this.breathTimer);
      this.breathTimer = -1;
    }
    if (this.glowTimer !== -1) {
      clearInterval(this.glowTimer);
      this.glowTimer = -1;
    }
    animateTo({ duration: 500, curve: Curve.EaseOut }, () => {
      this.coverScale = 1.0;
    });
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

  private toggleLyrics(): void {
    const target: boolean = !this.showLyrics;
    this.showLyrics = target;
    this.contentSwiper.changeIndex(target ? 1 : 0, true);
  }

  @Builder
  backgroundView() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: [[this.palette.primary, 0.0], [this.palette.secondary, 0.62], ['#07080C', 1.0]]
        })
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
        Text('正在播放')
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
      .onClick(() => this.toggleLyrics())
      .accessibilityText(this.showLyrics ? '显示封面' : '显示歌词')
      QueueIcon({
        iconSize: 28,
        color: '#E6FFFFFF',
        label: '播放队列',
        hitSize: 48,
        onTap: () => {
          router.pushUrl({ url: 'pages/QueuePage' });
        }
      })
    }
    .width('100%')
    .height(48)
    .padding({ left: 11, right: 11 })
  }

  @Builder
  coverView() {
    Stack({ alignContent: Alignment.Center }) {
      Circle()
        .width(this.coverSize + 30)
        .height(this.coverSize + 30)
        .fill(this.palette.accent)
        .opacity(this.glow * 0.35)
        .blur(60)
      Column() {
        CoverImage({
          path: this.snapshot.track === null ? '' : this.snapshot.track.coverPath,
          coverSize: this.coverSize,
          radius: 22
        })
      }
      .scale({ x: this.coverScale, y: this.coverScale })
      .shadow({ radius: 30, color: '#66000000', offsetY: 12 })
      .transition(TransitionEffect.OPACITY.animation({ duration: 220 }))
    }
    .width('100%')
    .height('100%')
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
    .transition(TransitionEffect.OPACITY.animation({ duration: 220 }))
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
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      HeartIcon({
        filled: this.snapshot.favorite,
        iconSize: 28,
        color: this.snapshot.favorite ? '#FF6B8A' : '#E6FFFFFF',
        label: this.snapshot.favorite ? '取消收藏' : '收藏',
        hitSize: 48,
        onTap: () => {
          PlayerService.get().toggleFavorite().catch(() => {});
        }
      })
    }
    .width('100%')
    .padding({ left: 19, right: 19, top: 10, bottom: 6 })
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

  build() {
    Stack() {
      this.backgroundView()
      Column() {
        this.topBar()
        // 封面和歌词放在 Swiper 里，左右滑动即可切换。
        Swiper(this.contentSwiper) {
          this.coverView()
          this.lyricView()
        }
        .index(this.showLyrics ? 1 : 0)
        .width('100%')
        .layoutWeight(1)
        .indicator(false)
        .loop(false)
        .onChange((index: number) => {
          this.showLyrics = index === 1;
        })
        .onAreaChange((oldValue: Area, newValue: Area) => {
          const width: number = Number(newValue.width);
          const height: number = Number(newValue.height);
          // 在上一个版本（封面最大 270、两侧留白 width-270）的基础上，把两侧留白缩小 1/3。
          const preferred: number = Math.min(width - 47, (width + 540) / 3);
          const target: number = Math.min(340, Math.max(120, Math.min(preferred, height - 24)));
          if (Math.abs(target - this.coverSize) > 1) {
            this.coverSize = target;
          }
        })
        this.infoView()
        // 与媒体库底部迷你播控同样的做法：容器延伸到底部安全区，内容整体下移到手势条上方。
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
      .height('100%')

      AppSideMenu({
        open: $menuOpen,
        current: this.menuPage
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#07080C')
  }
}
