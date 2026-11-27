import { PlayerSnapshot, PlayerStatus } from '../model/PlayerTypes';
import { trackArtist, trackTitle } from '../model/Track';
import { PlayerService } from '../service/PlayerService';
import { CoverImage } from './CoverImage';
import { AppIcon } from './Icons';

@Component
export struct MiniPlayer {
  @Prop snapshot: PlayerSnapshot = new PlayerSnapshot();
  onOpen: () => void = () => {};

  private progressPercent(): number {
    if (this.snapshot.duration <= 0) {
      return 0;
    }
    return Math.min(100, Math.max(0, this.snapshot.position / this.snapshot.duration * 100));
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
      color: $r('app.color.text_primary'),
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
      color: $r('app.color.text_primary'),
      label: '下一首',
      hitSize: 38,
      onTap: () => this.next()
    })
  }

  build() {
    Column() {
      Row() {
        Row()
          .width(`${this.progressPercent()}%`)
          .height(2)
          .backgroundColor($r('app.color.accent'))
          .borderRadius(1)
      }
      .width('100%')
      .height(2)
      .backgroundColor($r('app.color.divider'))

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
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text(this.snapshot.track === null ? '' : trackArtist(this.snapshot.track))
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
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
      .padding({ left: 10, right: 6, top: 6, bottom: 6 })
    }
    .width('100%')
    .backgroundColor($r('app.color.mini_player_background'))
    .borderRadius(14)
    .clip(true)
  }
}
