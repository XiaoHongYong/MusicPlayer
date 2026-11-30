import { promptAction, router } from '@kit.ArkUI';
import { AlbumInfo, PlayHistoryDay, PlayHistoryEntry, Track, trackArtist, trackTitle } from '../model/Track';
import { TrackRepository } from '../db/TrackRepository';
import { PlayerService } from '../service/PlayerService';
import { LibraryEvents } from '../service/LibraryEvents';
import { CoverImage } from '../components/CoverImage';
import { AppIcon } from '../components/Icons';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';
import { NavigationState } from '../common/NavigationState';

/** 历史页扁平列表项：日标题或播放记录。 */
class HistoryRow {
  kind: string = 'entry';
  key: string = '';
  label: string = '';
  entry: PlayHistoryEntry | null = null;
  track: Track | null = null;
  album: AlbumInfo | null = null;
  rank: number = 0;
  countLabel: string = '';
}

@Entry
@Component
struct HistoryPage {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @State historyRows: HistoryRow[] = [];
  @State mostRows: HistoryRow[] = [];
  @State albumRows: HistoryRow[] = [];
  @State mode: number = 0; // 0=按日 1=最常歌曲 2=最常专辑
  @State recentOnly: boolean = false; // 最常歌曲：近 30 天
  @State menuOpen: boolean = false;
  @State loading: boolean = false;
  private readonly menuPage: SideMenuPage = 'history';
  private libraryListener: () => void = () => {
    void this.load();
  };

  aboutToAppear(): void {
    LibraryEvents.subscribe(this.libraryListener);
    void this.load();
  }

  aboutToDisappear(): void {
    LibraryEvents.unsubscribe(this.libraryListener);
  }

  private async load(): Promise<void> {
    this.loading = true;
    try {
      const days: PlayHistoryDay[] = await TrackRepository.playHistoryByDay(500);
      const historyRows: HistoryRow[] = [];
      for (const day of days) {
        const header = new HistoryRow();
        header.kind = 'header';
        header.key = `h_${day.dateKey}`;
        header.label = day.label;
        historyRows.push(header);
        for (const entry of day.entries) {
          const row = new HistoryRow();
          row.kind = 'entry';
          row.key = `e_${entry.id}_${entry.playedAt}`;
          row.label = HistoryPage.formatClock(entry.playedAt);
          row.entry = entry;
          row.track = entry.track;
          historyRows.push(row);
        }
      }
      this.historyRows = historyRows;

      const since: number = this.recentOnly ? (Date.now() - 30 * 24 * 60 * 60 * 1000) : 0;
      const top: Track[] = await TrackRepository.mostPlayed(30, since);
      const mostRows: HistoryRow[] = [];
      for (let i = 0; i < top.length; i++) {
        const row = new HistoryRow();
        row.kind = 'entry';
        row.key = `m_${top[i].id}_${top[i].playCount}_${since}`;
        row.track = top[i];
        row.rank = i + 1;
        row.countLabel = `${top[i].playCount} 次`;
        mostRows.push(row);
      }
      this.mostRows = mostRows;

      const albums: AlbumInfo[] = await TrackRepository.mostPlayedAlbums(30);
      const albumRows: HistoryRow[] = [];
      for (let i = 0; i < albums.length; i++) {
        const row = new HistoryRow();
        row.kind = 'entry';
        row.key = `a_${albums[i].name}_${albums[i].trackCount}`;
        row.album = albums[i];
        row.rank = i + 1;
        row.countLabel = `${albums[i].trackCount} 首`;
        albumRows.push(row);
      }
      this.albumRows = albumRows;
    } finally {
      this.loading = false;
    }
  }

  private static formatClock(playedAt: number): string {
    if (playedAt <= 0) {
      return '';
    }
    const d = new Date(playedAt);
    const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
    const mm: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
    return `${hh}:${mm}`;
  }

  private playTrack(track: Track | null): void {
    if (track === null) {
      return;
    }
    PlayerService.get().playFromList([track], 0).catch((error: Error) => {
      promptAction.showToast({ message: `播放失败：${error.message}` });
    });
  }

  private playMostPlayed(): void {
    const list: Track[] = [];
    for (const row of this.mostRows) {
      if (row.track !== null) {
        list.push(row.track);
      }
    }
    if (list.length === 0) {
      return;
    }
    PlayerService.get().playFromList(list, 0).catch((error: Error) => {
      promptAction.showToast({ message: `播放失败：${error.message}` });
    });
  }

  private openAlbum(album: AlbumInfo | null): void {
    if (album === null) {
      return;
    }
    NavigationState.collectionType = 'album';
    NavigationState.collectionName = album.name;
    router.pushUrl({ url: 'pages/CollectionPage' });
  }

  private setMode(mode: number): void {
    this.mode = mode;
  }

  private setRecentOnly(on: boolean): void {
    this.recentOnly = on;
    void this.load();
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Row() {
          AppIcon({
            source: $r('app.media.ic_menu'),
            iconSize: 26,
            color: $r('app.color.text_primary'),
            label: '打开菜单',
            hitSize: 44,
            onTap: () => {
              this.menuOpen = true;
            }
          })
          Text('播放历史')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 8, right: 16, top: 10, bottom: 8 })

        Row({ space: 8 }) {
          Text('按日')
            .fontSize(12)
            .fontColor(this.mode === 0 ? '#FFFFFFFF' : $r('app.color.text_secondary'))
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(14)
            .backgroundColor(this.mode === 0 ? this.accentColor : '#12000000')
            .onClick(() => this.setMode(0))
          Text('最常歌曲')
            .fontSize(12)
            .fontColor(this.mode === 1 ? '#FFFFFFFF' : $r('app.color.text_secondary'))
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(14)
            .backgroundColor(this.mode === 1 ? this.accentColor : '#12000000')
            .onClick(() => this.setMode(1))
          Text('最常专辑')
            .fontSize(12)
            .fontColor(this.mode === 2 ? '#FFFFFFFF' : $r('app.color.text_secondary'))
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(14)
            .backgroundColor(this.mode === 2 ? this.accentColor : '#12000000')
            .onClick(() => this.setMode(2))
          Blank()
          if (this.mode === 1 && this.mostRows.length > 0) {
            Text('播放全部')
              .fontSize(12)
              .fontColor(this.accentColor)
              .onClick(() => this.playMostPlayed())
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 4, bottom: 4 })

        if (this.mode === 1) {
          Row({ space: 8 }) {
            Text('全部')
              .fontSize(11)
              .fontColor(!this.recentOnly ? '#FFFFFFFF' : $r('app.color.text_secondary'))
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(12)
              .backgroundColor(!this.recentOnly ? this.accentColor : '#12000000')
              .onClick(() => this.setRecentOnly(false))
            Text('近 30 天')
              .fontSize(11)
              .fontColor(this.recentOnly ? '#FFFFFFFF' : $r('app.color.text_secondary'))
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(12)
              .backgroundColor(this.recentOnly ? this.accentColor : '#12000000')
              .onClick(() => this.setRecentOnly(true))
            Blank()
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 2, bottom: 8 })
        }

        if (this.mode === 0) {
          this.historyList()
        } else if (this.mode === 1) {
          this.mostPlayedList()
        } else {
          this.mostAlbumList()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.page_background'))

      AppSideMenu({ open: $menuOpen, current: this.menuPage })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  historyList() {
    if (this.historyRows.length === 0) {
      Column() {
        Text(this.loading ? '加载中…' : '还没有播放记录')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      List() {
        ForEach(this.historyRows, (row: HistoryRow) => {
          ListItem() {
            if (row.kind === 'header') {
              Text(row.label)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .padding({ left: 16, right: 16, top: 14, bottom: 6 })
            } else if (row.track !== null) {
              Row({ space: 12 }) {
                CoverImage({ path: row.track.coverPath, coverSize: 44, radius: 8 })
                Column({ space: 2 }) {
                  Text(trackTitle(row.track))
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(trackArtist(row.track))
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
                .layoutWeight(1)
                Text(row.label)
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .onClick(() => this.playTrack(row.track))
            }
          }
        }, (row: HistoryRow) => row.key)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
  }

  @Builder
  mostPlayedList() {
    if (this.mostRows.length === 0) {
      Column() {
        Text(this.loading ? '加载中…' : (this.recentOnly ? '近 30 天还没有足够数据' : '还没有足够的播放数据'))
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      List() {
        ForEach(this.mostRows, (row: HistoryRow) => {
          ListItem() {
            if (row.track !== null) {
              Row({ space: 12 }) {
                Text(`${row.rank}`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
                  .width(22)
                CoverImage({ path: row.track.coverPath, coverSize: 44, radius: 8 })
                Column({ space: 2 }) {
                  Text(trackTitle(row.track))
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(trackArtist(row.track))
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
                .layoutWeight(1)
                Text(row.countLabel)
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .onClick(() => this.playTrack(row.track))
            }
          }
        }, (row: HistoryRow) => row.key)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
  }

  @Builder
  mostAlbumList() {
    if (this.albumRows.length === 0) {
      Column() {
        Text(this.loading ? '加载中…' : '还没有足够的专辑播放数据')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      List() {
        ForEach(this.albumRows, (row: HistoryRow) => {
          ListItem() {
            if (row.album !== null) {
              Row({ space: 12 }) {
                Text(`${row.rank}`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
                  .width(22)
                CoverImage({ path: row.album.coverPath, coverSize: 44, radius: 8 })
                Column({ space: 2 }) {
                  Text(row.album.name)
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(row.album.artist.length > 0 ? row.album.artist : '未知艺术家')
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
                .layoutWeight(1)
                Text(row.countLabel)
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .onClick(() => this.openAlbum(row.album))
            }
          }
        }, (row: HistoryRow) => row.key)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
  }
}
