import { Track, trackArtist, trackTitle } from '../model/Track';
import { Format } from '../common/Format';
import { CoverImage } from './CoverImage';

@Component
export struct SongRow {
  @Prop track: Track = new Track();
  showRemove: boolean = false;
  showReorder: boolean = false;
  canMoveUp: boolean = false;
  canMoveDown: boolean = false;
  onTap: (track: Track) => void = (track: Track) => {};
  onPlayNext: (track: Track) => void = (track: Track) => {};
  onInsertAndPlay: (track: Track) => void = (track: Track) => {};
  onAddToQueue: (track: Track) => void = (track: Track) => {};
  onToggleFavorite: (track: Track) => void = (track: Track) => {};
  onAddToPlaylist: (track: Track) => void = (track: Track) => {};
  onRemove: (track: Track) => void = (track: Track) => {};
  onMoveUp: (track: Track) => void = (track: Track) => {};
  onMoveDown: (track: Track) => void = (track: Track) => {};

  private subtitle(): string {
    const artist: string = trackArtist(this.track);
    if (this.track.album.length > 0) {
      return `${artist} · ${this.track.album}`;
    }
    return artist;
  }

  @Builder
  moreMenu() {
    Menu() {
      MenuItem({ content: '下一首播放' })
        .onClick(() => this.onPlayNext(this.track))
      MenuItem({ content: '立即插播' })
        .onClick(() => this.onInsertAndPlay(this.track))
      MenuItem({ content: '添加到播放队列' })
        .onClick(() => this.onAddToQueue(this.track))
      MenuItem({ content: this.track.favorite ? '取消收藏' : '收藏' })
        .onClick(() => this.onToggleFavorite(this.track))
      MenuItem({ content: '添加到歌单' })
        .onClick(() => this.onAddToPlaylist(this.track))
      if (this.showReorder && this.canMoveUp) {
        MenuItem({ content: '上移' })
          .onClick(() => this.onMoveUp(this.track))
      }
      if (this.showReorder && this.canMoveDown) {
        MenuItem({ content: '下移' })
          .onClick(() => this.onMoveDown(this.track))
      }
      if (this.showRemove) {
        MenuItem({ content: '从歌单移除' })
          .onClick(() => this.onRemove(this.track))
      }
    }
  }

  build() {
    Row({ space: 12 }) {
      Row({ space: 12 }) {
        CoverImage({ path: this.track.coverPath, coverSize: 48, radius: 6 })
        Column({ space: 3 }) {
          Text(trackTitle(this.track))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(this.subtitle())
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .onClick(() => this.onTap(this.track))

      Text(Format.duration(this.track.duration))
        .fontSize(12)
        .fontColor($r('app.color.text_secondary'))

      Stack() {
        Image($r('app.media.ic_more_horiz'))
          .width(22)
          .height(22)
          .fillColor($r('app.color.text_secondary'))
          .draggable(false)
      }
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .bindMenu(this.moreMenu())
    }
    .width('100%')
    .padding({ left: 16, right: 6, top: 8, bottom: 8 })
  }
}
