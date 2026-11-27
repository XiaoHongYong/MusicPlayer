import { PlayerSnapshot, PlayerStatus } from '../model/PlayerTypes';
import { trackArtist, trackTitle } from '../model/Track';
import { PlayerService } from '../service/PlayerService';
import { CoverImage } from './CoverImage';
import { AppIcon } from './Icons';

/** 底部迷你播控：使用播放页深色调，与曲库浅色列表区分开。 */
@Component
export struct MiniPlayer {
  @Prop snapshot: PlayerSnapshot = new PlayerSnapshot();
  @Prop contentShift: number = 0;
  onOpen: () => void = () => {};

  @State private dragging: boolean = false;
  @State private dragValue: number = 0;

  private onProgressChange(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.dragging = true;
      this.dragValue = value;
    } else if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
      this.dragging = false;
      PlayerService.get().seek(value);
    }
  }

  private toggle(): void {
    PlayerService.get().toggle().catch(() => {});
  }

  private next(): void {
    PlayerService.get().next().catch(() => {});
  }

  @Builder
  playPauseIcon() {
    AppIcon({
      source: this.snapshot.status === PlayerStatus.PLAYING ?
        $r('app.media.ic_pause') : $r('app.media.ic_play'),
      iconSize: 24,
      color: '#FFFFFFFF',
      label: this.snapshot.status === PlayerStatus.PLAYING ? '暂停' : '播放',
      hitSize: 38,
      onTap: () => this.toggle()
    })
  }

  @Builder
  nextIcon() {
    AppIcon({
      source: $r('app.media.ic_skip_next'),
      iconSize: 24,
      color: '#E6FFFFFF',
      label: '下一首',
      hitSize: 38,
      onTap: () => this.next()
    })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Row({ space: 12 }) {
          Row({ space: 12 }) {
            CoverImage({
              path: this.snapshot.track === null ? '' : this.snapshot.track.coverPath,
              coverSize: 44,
              radius: 8
            })
            Column({ space: 2 }) {
              Text(this.snapshot.track === null ? '未在播放' : trackTitle(this.snapshot.track))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Text(this.snapshot.track === null ? '' : trackArtist(this.snapshot.track))
                .fontSize(11)
                .fontColor('#99FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .layoutWeight(1)
          .onClick(() => this.onOpen())

          this.playPauseIcon()
          this.nextIcon()
        }
        .width('100%')
        .padding({ left: 12, right: 8, top: 8, bottom: 8 })
        .offset({ y: this.contentShift })
      }
      .width('100%')

      Slider({
        value: this.dragging ? this.dragValue : this.snapshot.position,
        min: 0,
        max: Math.max(1, this.snapshot.duration),
        style: SliderStyle.OutSet
      })
        .width('100%')
        .height(14)
        .trackThickness(2)
        .blockSize({ width: 7, height: 7 })
        .selectedColor('#FF7C93FF')
        .trackColor('#33FFFFFF')
        .blockColor('#FFFFFFFF')
        .showTips(false)
        .offset({ y: 5 })
        .accessibilityText('播放进度，可拖动')
        .onChange((value: number, mode: SliderChangeMode) => {
          this.onProgressChange(value, mode);
        })
    }
    .width('100%')
    .height(62)
    .backgroundColor('#FF12141A')
  }
}
