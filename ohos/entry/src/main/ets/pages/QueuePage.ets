import { router } from '@kit.ArkUI';
import { Track, trackArtist, trackTitle } from '../model/Track';
import { PlayerListener, PlayerSnapshot } from '../model/PlayerTypes';
import { PlayerService } from '../service/PlayerService';
import { CoverImage } from '../components/CoverImage';
import { AppIcon } from '../components/Icons';

@Entry
@Component
struct QueuePage {
  @State queue: Track[] = [];
  @State currentId: string = '';
  @State currentIndex: number = -1;

  private listener: PlayerListener = (snapshot: PlayerSnapshot) => {
    this.currentId = snapshot.track === null ? '' : snapshot.track.id;
    this.currentIndex = snapshot.queueIndex;
    if (snapshot.queueLength !== this.queue.length) {
      this.queue = PlayerService.get().queueTracks();
    }
  };

  aboutToAppear(): void {
    PlayerService.get().subscribe(this.listener);
    this.queue = PlayerService.get().queueTracks();
    const snapshot: PlayerSnapshot = PlayerService.get().snapshot();
    this.currentId = snapshot.track === null ? '' : snapshot.track.id;
    this.currentIndex = snapshot.queueIndex;
  }

  aboutToDisappear(): void {
    PlayerService.get().unsubscribe(this.listener);
  }

  private reload(): void {
    this.queue = PlayerService.get().queueTracks();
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

  build() {
    Column() {
      Row() {
        AppIcon({
          source: $r('app.media.ic_chevron_left'),
          iconSize: 26,
          color: $r('app.color.text_primary'),
          label: '返回',
          hitSize: 44,
          onTap: () => router.back()
        })
        Text('播放队列')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text('清空')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 10, right: 4 })
          .onClick(() => this.clearQueue())
      }
      .width('100%')
      .padding({ left: 8, right: 14, top: 10, bottom: 8 })

      if (this.queue.length === 0) {
        Column() {
          Text('播放队列为空')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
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
                    .fontColor(index === this.currentIndex ? $r('app.color.accent') : $r('app.color.text_secondary'))
                    .width(24)
                    .textAlign(TextAlign.Center)
                  CoverImage({ path: track.coverPath, coverSize: 42, radius: 6 })
                  Column({ space: 2 }) {
                    Text(trackTitle(track))
                      .fontSize(14)
                      .fontColor(index === this.currentIndex ? $r('app.color.accent') : $r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(trackArtist(track))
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
                .onClick(() => this.play(index))

                AppIcon({
                  source: $r('app.media.ic_arrow_up'),
                  iconSize: 18,
                  color: $r('app.color.text_secondary'),
                  label: '上移',
                  hitSize: 30,
                  disabled: index <= 0,
                  onTap: () => this.move(index, -1)
                })
                AppIcon({
                  source: $r('app.media.ic_arrow_down'),
                  iconSize: 18,
                  color: $r('app.color.text_secondary'),
                  label: '下移',
                  hitSize: 30,
                  disabled: index >= this.queue.length - 1,
                  onTap: () => this.move(index, 1)
                })
                AppIcon({
                  source: $r('app.media.ic_close'),
                  iconSize: 16,
                  color: $r('app.color.text_secondary'),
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
    .backgroundColor($r('app.color.page_background'))
  }
}
