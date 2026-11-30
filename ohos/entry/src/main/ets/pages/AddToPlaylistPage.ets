import { promptAction, router } from '@kit.ArkUI';
import { NavigationState } from '../common/NavigationState';
import { PlaylistInfo, Track, trackArtist, trackTitle } from '../model/Track';
import { PlaylistRepository } from '../db/PlaylistRepository';
import { TrackRepository } from '../db/TrackRepository';
import { LibraryEvents } from '../service/LibraryEvents';
import { CoverImage } from '../components/CoverImage';
import { AppIcon } from '../components/Icons';
import { PlaylistNameDialog } from '../components/PlaylistNameDialog';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';

@Entry
@Component
struct AddToPlaylistPage {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @State playlists: PlaylistInfo[] = [];
  @State songTitle: string = '';
  @State songArtist: string = '';

  private trackId: string = '';

  private createDialog: CustomDialogController = new CustomDialogController({
    builder: PlaylistNameDialog({
      dialogTitle: '新建歌单',
      initialName: '',
      onConfirm: (name: string) => {
        this.createAndAdd(name);
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center
  });

  aboutToAppear(): void {
    this.trackId = NavigationState.pendingTrackId;
    this.load();
  }

  private async load(): Promise<void> {
    this.playlists = await PlaylistRepository.list();
    if (this.trackId.length > 0) {
      const track: Track | null = await TrackRepository.getById(this.trackId);
      if (track !== null) {
        this.songTitle = trackTitle(track);
        this.songArtist = trackArtist(track);
      }
    }
  }

  private async addTo(playlist: PlaylistInfo): Promise<void> {
    if (this.trackId.length === 0) {
      return;
    }
    await PlaylistRepository.addTrack(playlist.id, this.trackId);
    promptAction.showToast({ message: `已添加到「${playlist.name}」` });
    LibraryEvents.notify();
    router.back();
  }

  private async createAndAdd(name: string): Promise<void> {
    const playlist: PlaylistInfo = await PlaylistRepository.create(name);
    if (this.trackId.length === 0) {
      promptAction.showToast({ message: '歌曲不存在' });
      return;
    }
    await PlaylistRepository.addTrack(playlist.id, this.trackId);
    promptAction.showToast({ message: `已添加到「${playlist.name}」` });
    LibraryEvents.notify();
    router.back();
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
          Text('添加到歌单')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Text(this.songTitle.length > 0 ? `${this.songTitle} · ${this.songArtist}` : '')
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Button('新建')
          .height(30)
          .fontSize(12)
          .backgroundColor('#1A5A7BFF')
          .fontColor(this.accentColor)
          .onClick(() => {
            this.createDialog.open();
          })
      }
      .width('100%')
      .padding({ left: 8, right: 16, top: 10, bottom: 8 })

      if (this.playlists.length === 0) {
        Column({ space: 8 }) {
          Text('还没有歌单')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
          Text('点击右上角新建歌单')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .padding({ top: 60 })
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(this.playlists, (playlist: PlaylistInfo) => {
            ListItem() {
              Row({ space: 12 }) {
                CoverImage({ path: playlist.coverPath, coverSize: 48, radius: 8 })
                Column({ space: 2 }) {
                  Text(playlist.name)
                    .fontSize(15)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(`${playlist.trackCount} 首歌曲`)
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Image($r('app.media.ic_add'))
                  .width(20)
                  .height(20)
                  .fillColor(this.accentColor)
                  .draggable(false)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })
              .onClick(() => this.addTo(playlist))
            }
          }, (playlist: PlaylistInfo) => `${playlist.id}_${playlist.trackCount}`)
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
