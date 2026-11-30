import { Track, trackArtist, trackTitle } from '../model/Track';
import { PlayerListener, PlayerSnapshot } from '../model/PlayerTypes';
import { PlayerService } from '../service/PlayerService';
import { CoverImage } from './CoverImage';
import { AppIcon } from './Icons';

/**
 * 播放队列列表面板，可嵌入正在播放页或独立队列页。
 */
@Component
export struct QueuePanel {
  @Prop accentColor: string = '#7C93FF';
  /** true：深色沉浸样式（正在播放）；false：跟随系统主题色。 */
  @Prop dark: boolean = false;
  @Prop showHeader: boolean = true;

  @State private queue: Track[] = [];
  @State private currentIndex: number = -1;

  private listener: PlayerListener = (snapshot: PlayerSnapshot) => {
    this.currentIndex = snapshot.queueIndex;
    if (snapshot.queueLength !== this.queue.length) {
      this.queue = PlayerService.get().queueTracks();
    }
  };

  aboutToAppear(): void {
    PlayerService.get().subscribe(this.listener);
    this.queue = PlayerService.get().queueTracks();
    this.currentIndex = PlayerService.get().snapshot().queueIndex;
  }

  aboutToDisappear(): void {
    PlayerService.get().unsubscribe(this.listener);
  }

  private reload(): void {
    this.queue = PlayerService.get().queueTracks();
    this.currentIndex = PlayerService.get().snapshot().queueIndex;
  }

  private play(index: number): void {
    PlayerService.get().playAtQueueIndex(index).catch(() => {});
  }

  private move(index: number, delta: number): void {
    PlayerService.get().moveQueueItem(index, index + delta);
    this.reload();
  }

  private remove(index: number): void {
    PlayerService.get().removeQueueAt(index);
    this.reload();
  }

  private clearQueue(): void {
    PlayerService.get().clearQueue();
    this.reload();
  }

  private primaryColor(): ResourceColor {
    return this.dark ? '#E6FFFFFF' : $r('app.color.text_primary');
  }

  private secondaryColor(): ResourceColor {
    return this.dark ? '#99FFFFFF' : $r('app.color.text_secondary');
  }

  @Builder
  headerView() {
    Row() {
      Text('播放队列')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.primaryColor())
        .layoutWeight(1)
      Text('清空')
        .fontSize(13)
        .fontColor(this.secondaryColor())
        .padding({ left: 10, right: 4 })
        .onClick(() => this.clearQueue())
    }
    .width('100%')
    .padding({ left: 16, right: 12, top: 4, bottom: 8 })
  }

  build() {
    Column() {
      if (this.showHeader) {
        this.headerView()
      }

      if (this.queue.length === 0) {
        Column() {
          Text('播放队列为空')
            .fontSize(14)
            .fontColor(this.secondaryColor())
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(this.queue, (track: Track, index: number) => {
            ListItem() {
              Row({ space: 10 }) {
                Row({ space: 10 }) {
                  Text(`${index + 1}`)
                    .fontSize(12)
                    .fontColor(index === this.currentIndex ? this.accentColor : this.secondaryColor())
                    .width(24)
                    .textAlign(TextAlign.Center)
                  CoverImage({ path: track.coverPath, coverSize: 42, radius: 6 })
                  Column({ space: 2 }) {
                    Text(trackTitle(track))
                      .fontSize(14)
                      .fontColor(index === this.currentIndex ? this.accentColor : this.primaryColor())
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(trackArtist(track))
                      .fontSize(11)
                      .fontColor(index === this.currentIndex ? this.accentColor : this.secondaryColor())
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .layoutWeight(1)
                .onClick(() => this.play(index))

                AppIcon({
                  source: $r('app.media.ic_arrow_up'),
                  iconSize: 18,
                  color: this.secondaryColor(),
                  label: '上移',
                  hitSize: 30,
                  disabled: index <= 0,
                  onTap: () => this.move(index, -1)
                })
                AppIcon({
                  source: $r('app.media.ic_arrow_down'),
                  iconSize: 18,
                  color: this.secondaryColor(),
                  label: '下移',
                  hitSize: 30,
                  disabled: index >= this.queue.length - 1,
                  onTap: () => this.move(index, 1)
                })
                AppIcon({
                  source: $r('app.media.ic_close'),
                  iconSize: 16,
                  color: this.secondaryColor(),
                  label: '从队列移除',
                  hitSize: 30,
                  onTap: () => this.remove(index)
                })
              }
              .width('100%')
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            }
          }, (track: Track, index: number) => `${index}_${track.id}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }
}
