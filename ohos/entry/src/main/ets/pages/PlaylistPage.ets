import { promptAction, router } from '@kit.ArkUI';
import { NavigationState } from '../common/NavigationState';
import { PlaylistInfo, Track } from '../model/Track';
import { PlaylistRepository } from '../db/PlaylistRepository';
import { TrackRepository } from '../db/TrackRepository';
import { PlayerService } from '../service/PlayerService';
import { LibraryEvents } from '../service/LibraryEvents';
import { SongRow } from '../components/SongRow';
import { PlaylistNameDialog } from '../components/PlaylistNameDialog';
import { AppIcon } from '../components/Icons';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';

@Entry
@Component
struct PlaylistPage {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @State playlistName: string = '';
  @State tracks: Track[] = [];
  @State loading: boolean = false;

  private playlistId: string = '';
  private renameDialog: CustomDialogController | null = null;
  private libraryListener: () => void = () => {
    this.load();
  };

  aboutToAppear(): void {
    this.playlistId = NavigationState.playlistId;
    LibraryEvents.subscribe(this.libraryListener);
    this.load();
  }

  aboutToDisappear(): void {
    LibraryEvents.unsubscribe(this.libraryListener);
  }

  private async load(): Promise<void> {
    if (this.playlistId.length === 0) {
      return;
    }
    this.loading = true;
    try {
      const info: PlaylistInfo | null = await PlaylistRepository.get(this.playlistId);
      if (info !== null) {
        this.playlistName = info.name;
      }
      this.tracks = await PlaylistRepository.tracks(this.playlistId);
    } finally {
      this.loading = false;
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

  private async removeTrack(track: Track): Promise<void> {
    await PlaylistRepository.removeTrack(this.playlistId, track.id);
    await this.load();
    LibraryEvents.notify();
  }

  private async moveTrack(track: Track, delta: number): Promise<void> {
    await PlaylistRepository.moveTrack(this.playlistId, track.id, delta);
    await this.load();
    LibraryEvents.notify();
  }

  private async toggleFavorite(track: Track): Promise<void> {
    const favorite: boolean = !track.favorite;
    await TrackRepository.setFavorite(track.id, favorite);
    PlayerService.get().syncFavorite(track.id, favorite);
    await this.load();
    LibraryEvents.notify();
  }

  private openRenameDialog(): void {
    this.renameDialog = new CustomDialogController({
      builder: PlaylistNameDialog({
        dialogTitle: '重命名歌单',
        initialName: this.playlistName,
        onConfirm: (name: string) => {
          this.renamePlaylist(name);
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center
    });
    this.renameDialog.open();
  }

  private async renamePlaylist(name: string): Promise<void> {
    await PlaylistRepository.rename(this.playlistId, name);
    this.playlistName = name;
    LibraryEvents.notify();
  }

  private confirmDelete(): void {
    AlertDialog.show({
      title: '删除歌单',
      message: `确定删除「${this.playlistName}」吗？歌曲文件不会被删除。`,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#FF4D4F',
        action: () => {
          this.deletePlaylist();
        }
      }
    });
  }

  private async deletePlaylist(): Promise<void> {
    await PlaylistRepository.remove(this.playlistId);
    promptAction.showToast({ message: '歌单已删除' });
    LibraryEvents.notify();
    router.back();
  }

  @Builder
  moreMenu() {
    Menu() {
      MenuItem({ content: '重命名' })
        .onClick(() => this.openRenameDialog())
      MenuItem({ content: '删除歌单' })
        .onClick(() => this.confirmDelete())
    }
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
          Text(this.playlistName.length > 0 ? this.playlistName : '歌单')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${this.tracks.length} 首歌曲`)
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
        Stack() {
          Image($r('app.media.ic_more_horiz'))
            .width(22)
            .height(22)
            .fillColor($r('app.color.text_primary'))
            .draggable(false)
        }
        .padding({ left: 10, right: 4 })
        .bindMenu(this.moreMenu())
      }
      .width('100%')
      .padding({ left: 8, right: 14, top: 10, bottom: 8 })

      if (this.tracks.length === 0) {
        Column({ space: 8 }) {
          Text('歌单里还没有歌曲')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
          Text('在歌曲列表中长按选择「添加到歌单」')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .padding({ top: 60 })
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(this.tracks, (track: Track, index: number) => {
            ListItem() {
              SongRow({
                track: track,
                showRemove: true,
                showReorder: true,
                canMoveUp: index > 0,
                canMoveDown: index < this.tracks.length - 1,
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
                },
                onRemove: (item: Track) => {
                  this.removeTrack(item);
                },
                onMoveUp: (item: Track) => {
                  void this.moveTrack(item, -1);
                },
                onMoveDown: (item: Track) => {
                  void this.moveTrack(item, 1);
                }
              })
            }
          }, (track: Track, index: number) => `${index}_${track.id}_${track.favorite}_${track.rating}`)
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
