import { promptAction, router } from '@kit.ArkUI';
import { NavigationState } from '../common/NavigationState';
import { Track, trackArtist } from '../model/Track';
import { TrackRepository } from '../db/TrackRepository';
import { PlayerService } from '../service/PlayerService';
import { LibraryEvents } from '../service/LibraryEvents';
import { SongRow } from '../components/SongRow';
import { CoverImage } from '../components/CoverImage';
import { AppIcon } from '../components/Icons';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';

@Entry
@Component
struct CollectionPage {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @State tracks: Track[] = [];
  @State title: string = '';
  @State subtitle: string = '';
  @State coverPath: string = '';
  private collectionType: string = 'album';
  private collectionName: string = '';

  aboutToAppear(): void {
    this.collectionType = NavigationState.collectionType;
    this.collectionName = NavigationState.collectionName;
    this.title = this.collectionName;
    this.load();
  }

  private async load(): Promise<void> {
    if (this.collectionType === 'artist') {
      this.tracks = await TrackRepository.artistTracks(this.collectionName);
      this.subtitle = `艺术家 · ${this.tracks.length} 首歌曲`;
    } else {
      this.tracks = await TrackRepository.albumTracks(this.collectionName);
      this.subtitle = `专辑 · ${this.tracks.length} 首歌曲`;
    }
    if (this.tracks.length > 0) {
      this.coverPath = this.tracks[0].coverPath;
      if (this.collectionType === 'album') {
        const artist: string = trackArtist(this.tracks[0]);
        this.subtitle = `${artist} · ${this.tracks.length} 首歌曲`;
      }
    }
  }

  private playAll(): void {
    if (this.tracks.length === 0) {
      return;
    }
    PlayerService.get().playFromList(this.tracks.slice(0), 0).catch((error: Error) => {
      promptAction.showToast({ message: `播放失败：${error.message}` });
    });
  }

  private playTrack(track: Track): void {
    let index: number = -1;
    for (let i = 0; i < this.tracks.length; i++) {
      if (this.tracks[i].id === track.id) {
        index = i;
        break;
      }
    }
    if (index >= 0) {
      PlayerService.get().playFromList(this.tracks.slice(0), index).catch((error: Error) => {
        promptAction.showToast({ message: `播放失败：${error.message}` });
      });
    }
  }

  private async toggleFavorite(track: Track): Promise<void> {
    const favorite: boolean = !track.favorite;
    await TrackRepository.setFavorite(track.id, favorite);
    PlayerService.get().syncFavorite(track.id, favorite);
    LibraryEvents.notify();
    this.load();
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
        Column({ space: 2 }) {
          Text(this.title)
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.subtitle)
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Button('播放全部')
          .height(30)
          .fontSize(12)
          .backgroundColor('#1A5A7BFF')
          .fontColor(this.accentColor)
          .onClick(() => this.playAll())
      }
      .width('100%')
      .padding({ left: 8, right: 16, top: 10, bottom: 8 })

      if (this.collectionType === 'album' && this.coverPath.length > 0) {
        Row({ space: 14 }) {
          CoverImage({ path: this.coverPath, coverSize: 92, radius: 12 })
          Column({ space: 4 }) {
            Text(this.title)
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.subtitle)
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 4, bottom: 10 })
      }

      List() {
        ForEach(this.tracks, (track: Track) => {
          ListItem() {
            SongRow({
              track: track,
              onTap: (item: Track) => this.playTrack(item),
              onPlayNext: (item: Track) => {
                PlayerService.get().enqueueNext(item);
                promptAction.showToast({ message: '已添加到下一首播放' });
              },
              onInsertAndPlay: (item: Track) => {
                PlayerService.get().insertAndPlay(item).catch((error: Error) => {
                  promptAction.showToast({ message: `插播失败：${error.message}` });
                });
              },
              onAddToQueue: (item: Track) => {
                PlayerService.get().appendToQueue(item);
                promptAction.showToast({ message: '已添加到播放队列' });
              },
              onToggleFavorite: (item: Track) => {
                this.toggleFavorite(item);
              },
              onAddToPlaylist: (item: Track) => {
                NavigationState.pendingTrackId = item.id;
                router.pushUrl({ url: 'pages/AddToPlaylistPage' });
              }
            })
          }
        }, (track: Track) => `${track.id}_${track.favorite}_${track.rating}`)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}
