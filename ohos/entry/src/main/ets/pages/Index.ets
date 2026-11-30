import { promptAction, router, window } from '@kit.ArkUI';
import { AppContext } from '../common/AppContext';
import { Format } from '../common/Format';
import { SystemBars } from '../common/SystemBars';
import { ACCENT_STORAGE_KEY, DEFAULT_ACCENT } from '../common/Theme';
import {
  HOME_TAB_HISTORY,
  HOME_TAB_KEY,
  HOME_TAB_LIBRARY,
  HOME_TAB_QUEUE,
  NavigationState
} from '../common/NavigationState';
import { AlbumInfo, ArtistInfo, PlaylistInfo, Track, TrackSort } from '../model/Track';
import { LyricSearchHit } from '../model/Lyric';
import { PlayerListener, PlayerSnapshot } from '../model/PlayerTypes';
import { MusicDatabase } from '../db/MusicDatabase';
import { TrackRepository } from '../db/TrackRepository';
import { PlaylistRepository } from '../db/PlaylistRepository';
import { LyricRepository } from '../db/LyricRepository';
import { PlayerService } from '../service/PlayerService';
import { LibraryEvents } from '../service/LibraryEvents';
import { ImportResult, ImportService } from '../service/ImportService';
import { SongRow } from '../components/SongRow';
import { MiniPlayer } from '../components/MiniPlayer';
import { CoverImage } from '../components/CoverImage';
import { PlaylistNameDialog } from '../components/PlaylistNameDialog';
import { QueuePanel } from '../components/QueuePanel';
import { HistoryPanel } from '../components/HistoryPanel';
import { AppSideMenu, SideMenuPage } from '../components/AppSideMenu';
import { AppIcon } from '../components/Icons';

const PAGE_SIZE: number = 200;
const TAB_SONGS: number = 0;
const TAB_ALBUMS: number = 1;
const TAB_ARTISTS: number = 2;
const TAB_PLAYLISTS: number = 3;
const TAB_FAVORITES: number = 4;
const TAB_RATED: number = 5;

@Entry
@Component
struct Index {
  @StorageProp(ACCENT_STORAGE_KEY) accentColor: string = DEFAULT_ACCENT;
  @Watch('onHomeTabChanged')
  @StorageLink(HOME_TAB_KEY) homeTab: number = HOME_TAB_LIBRARY;
  @State player: PlayerSnapshot = PlayerService.get().snapshot();
  @State activeTab: number = TAB_SONGS;
  @State menuPage: SideMenuPage = 'library';
  @State songs: Track[] = [];
  @State songTotal: number = 0;
  @State songSort: TrackSort = TrackSort.TITLE;
  @State albums: AlbumInfo[] = [];
  @State artists: ArtistInfo[] = [];
  @State playlists: PlaylistInfo[] = [];
  @State favorites: Track[] = [];
  @State ratedTracks: Track[] = [];
  @State ratedMin: number = 4;
  @State searchText: string = '';
  @State searchTracks: Track[] = [];
  @State searchAlbums: AlbumInfo[] = [];
  @State searchArtists: ArtistInfo[] = [];
  @State searchPlaylists: PlaylistInfo[] = [];
  @State searchLyrics: LyricSearchHit[] = [];
  @State importing: boolean = false;
  @State importMessage: string = '';
  @State miniPlayerShift: number = 0;
  @State menuOpen: boolean = false;
  /** 主 Tab 文字实测宽度（vp），指示条与之对齐。 */
  @State homeTabTextW0: number = 0;
  @State homeTabTextW1: number = 0;
  @State homeTabTextW2: number = 0;
  private homeTabsController: TabsController = new TabsController();

  private songLoading: boolean = false;
  private songReloadPending: boolean = false;
  private searchTimer: number = -1;
  /** 合并启动同步等短时间多次 LibraryEvents，避免列表闪烁。 */
  private libraryRefreshTimer: number = -1;

  private onHomeTabChanged(): void {
    this.syncMenuPage();
    this.homeTabsController.changeIndex(this.homeTab);
  }

  private syncMenuPage(): void {
    if (this.homeTab === HOME_TAB_QUEUE) {
      this.menuPage = 'queue';
    } else if (this.homeTab === HOME_TAB_HISTORY) {
      this.menuPage = 'history';
    } else {
      this.menuPage = 'library';
    }
  }

  private playerListener: PlayerListener = (snapshot: PlayerSnapshot) => {
    const current: PlayerSnapshot = this.player;
    const currentId: string = current.track === null ? '' : current.track.id;
    const nextId: string = snapshot.track === null ? '' : snapshot.track.id;
    const miniChanged: boolean = (current.track === null) !== (snapshot.track === null);
    if (currentId === nextId && current.status === snapshot.status &&
      current.shuffle === snapshot.shuffle && current.repeatMode === snapshot.repeatMode &&
      current.favorite === snapshot.favorite && current.queueLength === snapshot.queueLength &&
      Math.abs(current.position - snapshot.position) < 1500) {
      return;
    }
    this.player = snapshot;
    if (miniChanged) {
      SystemBars.applyLibrary(snapshot.track !== null);
    }
  };

  private libraryListener: () => void = () => {
    this.scheduleRefreshLibrary();
  };

  private createPlaylistDialog: CustomDialogController = new CustomDialogController({
    builder: PlaylistNameDialog({
      dialogTitle: '新建歌单',
      initialName: '',
      onConfirm: (name: string) => {
        this.createPlaylist(name);
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center
  });

  aboutToAppear(): void {
    PlayerService.get().subscribe(this.playerListener);
    LibraryEvents.subscribe(this.libraryListener);
    SystemBars.applyLibrary(this.player.track !== null);
    this.syncMenuPage();
    this.updateMiniPlayerShift();
    this.init();
  }

  onPageShow(): void {
    SystemBars.applyLibrary(this.player.track !== null);
    this.syncMenuPage();
    this.homeTabsController.changeIndex(this.homeTab);
    this.updateMiniPlayerShift();
  }

  /**
   * 手势导航时把迷你播控内容下移到导航条区域，只给底部手势条留出小间距；三键导航则不下移。
   */
  private async updateMiniPlayerShift(): Promise<void> {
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
      this.miniPlayerShift = hasGestureBar ? Math.max(0, reservedVp - 8) : 0;
    } catch (error) {
      this.miniPlayerShift = 0;
    }
  }

  aboutToDisappear(): void {
    PlayerService.get().unsubscribe(this.playerListener);
    LibraryEvents.unsubscribe(this.libraryListener);
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    if (this.libraryRefreshTimer >= 0) {
      clearTimeout(this.libraryRefreshTimer);
      this.libraryRefreshTimer = -1;
    }
  }

  private async init(): Promise<void> {
    await MusicDatabase.ready(AppContext.get());
    await this.loadSongCount();
    await this.loadSongs(true);
  }

  private async loadSongCount(): Promise<void> {
    this.songTotal = await TrackRepository.count();
  }

  private async loadSongs(reset: boolean): Promise<void> {
    if (this.songLoading) {
      if (reset) {
        this.songReloadPending = true;
      }
      return;
    }
    this.songLoading = true;
    try {
      const offset: number = reset ? 0 : this.songs.length;
      const page: Track[] = await TrackRepository.page(offset, PAGE_SIZE, this.songSort);
      if (reset) {
        this.songs = page;
      } else {
        this.songs = this.songs.concat(page);
      }
      this.songTotal = await TrackRepository.count();
    } finally {
      this.songLoading = false;
      if (this.songReloadPending) {
        this.songReloadPending = false;
        this.loadSongs(true);
      }
    }
  }

  private async loadAlbums(): Promise<void> {
    this.albums = await TrackRepository.albums();
  }

  private async loadArtists(): Promise<void> {
    this.artists = await TrackRepository.artists();
  }

  private async loadPlaylists(): Promise<void> {
    this.playlists = await PlaylistRepository.list();
  }

  private async loadFavorites(): Promise<void> {
    this.favorites = await TrackRepository.favorites();
  }

  private async loadRated(): Promise<void> {
    this.ratedTracks = await TrackRepository.byMinRating(this.ratedMin);
  }

  private ensureTab(index: number, force: boolean = false): void {
    switch (index) {
      case TAB_SONGS:
        if (force || this.songs.length === 0) {
          this.loadSongs(true);
        }
        break;
      case TAB_ALBUMS:
        if (force || this.albums.length === 0) {
          this.loadAlbums();
        }
        break;
      case TAB_ARTISTS:
        if (force || this.artists.length === 0) {
          this.loadArtists();
        }
        break;
      case TAB_PLAYLISTS:
        this.loadPlaylists();
        break;
      case TAB_FAVORITES:
        this.loadFavorites();
        break;
      case TAB_RATED:
        this.loadRated();
        break;
      default:
        break;
    }
  }

  /** 启动自动同步会连发 notify（元数据 + 分批下音频/封面）；合并到一次刷新。 */
  private scheduleRefreshLibrary(): void {
    if (this.libraryRefreshTimer >= 0) {
      clearTimeout(this.libraryRefreshTimer);
    }
    this.libraryRefreshTimer = setTimeout(() => {
      this.libraryRefreshTimer = -1;
      this.refreshLibrary();
    }, 450);
  }

  /**
   * 曲库变更后重查当前 Tab。不要先清空列表——同步期间频繁 notify 会先闪空白再填回。
   */
  private refreshLibrary(): void {
    void this.loadSongCount();
    this.ensureTab(this.activeTab, true);
    if (this.searchText.trim().length > 0) {
      this.runSearch(this.searchText.trim());
    }
  }

  private onSearchChange(value: string): void {
    this.searchText = value;
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const query: string = value.trim();
    if (query.length === 0) {
      this.searchTracks = [];
      this.searchAlbums = [];
      this.searchArtists = [];
      this.searchPlaylists = [];
      this.searchLyrics = [];
      return;
    }
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      this.runSearch(query);
    }, 280);
  }

  private async runSearch(query: string): Promise<void> {
    const tracks: Track[] = await TrackRepository.search(query, 100);
    const albums: AlbumInfo[] = await TrackRepository.searchAlbums(query, 30);
    const artists: ArtistInfo[] = await TrackRepository.searchArtists(query, 30);
    const playlists: PlaylistInfo[] = await PlaylistRepository.search(query, 30);
    const lyrics: LyricSearchHit[] = await LyricRepository.searchContent(query, 30);
    if (this.searchText.trim() !== query) {
      return;
    }
    this.searchTracks = tracks;
    this.searchAlbums = albums;
    this.searchArtists = artists;
    this.searchPlaylists = playlists;
    this.searchLyrics = lyrics;
  }

  private async playLyricHit(hit: LyricSearchHit): Promise<void> {
    const track: Track | null = await TrackRepository.getById(hit.trackId);
    if (track === null) {
      promptAction.showToast({ message: '歌曲不存在或已失效' });
      return;
    }
    this.playTrackFrom([track], track);
  }

  private indexOfTrack(list: Track[], track: Track): number {
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === track.id) {
        return i;
      }
    }
    return -1;
  }

  private playTrackFrom(list: Track[], track: Track): void {
    const index: number = this.indexOfTrack(list, track);
    if (index < 0) {
      return;
    }
    PlayerService.get().playFromList(list.slice(0), index).catch((error: Error) => {
      promptAction.showToast({ message: `播放失败：${error.message}` });
    });
  }

  private playNext(track: Track): void {
    PlayerService.get().enqueueNext(track);
    promptAction.showToast({ message: '已添加到下一首播放' });
  }

  private insertAndPlay(track: Track): void {
    PlayerService.get().insertAndPlay(track).catch((error: Error) => {
      promptAction.showToast({ message: `插播失败：${error.message}` });
    });
  }

  private addToQueue(track: Track): void {
    PlayerService.get().appendToQueue(track);
    promptAction.showToast({ message: '已添加到播放队列' });
  }

  private async loadCollectionTracks(kind: string, name: string): Promise<Track[]> {
    if (kind === 'artist') {
      return TrackRepository.artistTracks(name);
    }
    return TrackRepository.albumTracks(name);
  }

  private async playCollection(kind: string, name: string): Promise<void> {
    const tracks: Track[] = await this.loadCollectionTracks(kind, name);
    if (tracks.length === 0) {
      promptAction.showToast({ message: '没有可播放的歌曲' });
      return;
    }
    PlayerService.get().playFromList(tracks.slice(0), 0).catch((error: Error) => {
      promptAction.showToast({ message: `播放失败：${error.message}` });
    });
  }

  private async playNextCollection(kind: string, name: string): Promise<void> {
    const tracks: Track[] = await this.loadCollectionTracks(kind, name);
    if (tracks.length === 0) {
      promptAction.showToast({ message: '没有可播放的歌曲' });
      return;
    }
    PlayerService.get().enqueueNextMany(tracks);
    promptAction.showToast({ message: `已添加 ${tracks.length} 首到下一首播放` });
  }

  private async insertAndPlayCollection(kind: string, name: string): Promise<void> {
    const tracks: Track[] = await this.loadCollectionTracks(kind, name);
    if (tracks.length === 0) {
      promptAction.showToast({ message: '没有可播放的歌曲' });
      return;
    }
    PlayerService.get().insertAndPlayMany(tracks).catch((error: Error) => {
      promptAction.showToast({ message: `插播失败：${error.message}` });
    });
  }

  private async addCollectionToQueue(kind: string, name: string): Promise<void> {
    const tracks: Track[] = await this.loadCollectionTracks(kind, name);
    if (tracks.length === 0) {
      promptAction.showToast({ message: '没有可添加的歌曲' });
      return;
    }
    PlayerService.get().appendToQueueMany(tracks);
    promptAction.showToast({ message: `已添加 ${tracks.length} 首到播放队列` });
  }

  @Builder
  albumMoreMenu(album: AlbumInfo) {
    Menu() {
      MenuItem({ content: '播放全部' })
        .onClick(() => {
          void this.playCollection('album', album.name);
        })
      MenuItem({ content: '下一首播放' })
        .onClick(() => {
          void this.playNextCollection('album', album.name);
        })
      MenuItem({ content: '立即插播' })
        .onClick(() => {
          void this.insertAndPlayCollection('album', album.name);
        })
      MenuItem({ content: '添加到播放队列' })
        .onClick(() => {
          void this.addCollectionToQueue('album', album.name);
        })
    }
  }

  @Builder
  artistMoreMenu(artist: ArtistInfo) {
    Menu() {
      MenuItem({ content: '播放全部' })
        .onClick(() => {
          void this.playCollection('artist', artist.name);
        })
      MenuItem({ content: '下一首播放' })
        .onClick(() => {
          void this.playNextCollection('artist', artist.name);
        })
      MenuItem({ content: '立即插播' })
        .onClick(() => {
          void this.insertAndPlayCollection('artist', artist.name);
        })
      MenuItem({ content: '添加到播放队列' })
        .onClick(() => {
          void this.addCollectionToQueue('artist', artist.name);
        })
    }
  }

  private async toggleFavoriteOf(track: Track): Promise<void> {
    const current: Track | null = this.player.track;
    if (current !== null && current.id === track.id) {
      await PlayerService.get().toggleFavorite();
      return;
    }
    const favorite: boolean = !track.favorite;
    await TrackRepository.setFavorite(track.id, favorite);
    PlayerService.get().syncFavorite(track.id, favorite);
    LibraryEvents.notify();
  }

  private addToPlaylist(track: Track): void {
    NavigationState.pendingTrackId = track.id;
    router.pushUrl({ url: 'pages/AddToPlaylistPage' });
  }

  private openAlbum(album: AlbumInfo): void {
    NavigationState.collectionType = 'album';
    NavigationState.collectionName = album.name;
    router.pushUrl({ url: 'pages/CollectionPage' });
  }

  private openArtist(artist: ArtistInfo): void {
    NavigationState.collectionType = 'artist';
    NavigationState.collectionName = artist.name;
    router.pushUrl({ url: 'pages/CollectionPage' });
  }

  private openPlaylist(playlist: PlaylistInfo): void {
    NavigationState.playlistId = playlist.id;
    router.pushUrl({ url: 'pages/PlaylistPage' });
  }

  private async createPlaylist(name: string): Promise<void> {
    await PlaylistRepository.create(name);
    promptAction.showToast({ message: '歌单已创建' });
    LibraryEvents.notify();
  }

  private async playPlaylist(playlist: PlaylistInfo): Promise<void> {
    const tracks: Track[] = await PlaylistRepository.tracks(playlist.id);
    if (tracks.length === 0) {
      promptAction.showToast({ message: '歌单为空' });
      return;
    }
    PlayerService.get().playFromList(tracks.slice(0), 0).catch((error: Error) => {
      promptAction.showToast({ message: `播放失败：${error.message}` });
    });
  }

  private async playNextPlaylist(playlist: PlaylistInfo): Promise<void> {
    const tracks: Track[] = await PlaylistRepository.tracks(playlist.id);
    if (tracks.length === 0) {
      promptAction.showToast({ message: '歌单为空' });
      return;
    }
    PlayerService.get().enqueueNextMany(tracks);
    promptAction.showToast({ message: `已添加 ${tracks.length} 首到下一首播放` });
  }

  private async insertAndPlayPlaylist(playlist: PlaylistInfo): Promise<void> {
    const tracks: Track[] = await PlaylistRepository.tracks(playlist.id);
    if (tracks.length === 0) {
      promptAction.showToast({ message: '歌单为空' });
      return;
    }
    PlayerService.get().insertAndPlayMany(tracks).catch((error: Error) => {
      promptAction.showToast({ message: `插播失败：${error.message}` });
    });
  }

  private async addPlaylistToQueue(playlist: PlaylistInfo): Promise<void> {
    const tracks: Track[] = await PlaylistRepository.tracks(playlist.id);
    if (tracks.length === 0) {
      promptAction.showToast({ message: '歌单为空' });
      return;
    }
    PlayerService.get().appendToQueueMany(tracks);
    promptAction.showToast({ message: `已添加 ${tracks.length} 首到播放队列` });
  }

  private openRenamePlaylistDialog(playlist: PlaylistInfo): void {
    const dialog: CustomDialogController = new CustomDialogController({
      builder: PlaylistNameDialog({
        dialogTitle: '重命名歌单',
        initialName: playlist.name,
        onConfirm: (name: string) => {
          this.renamePlaylist(playlist.id, name);
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center
    });
    dialog.open();
  }

  private async renamePlaylist(id: string, name: string): Promise<void> {
    await PlaylistRepository.rename(id, name);
    promptAction.showToast({ message: '歌单已重命名' });
    LibraryEvents.notify();
  }

  private confirmDeletePlaylist(playlist: PlaylistInfo): void {
    AlertDialog.show({
      title: '删除歌单',
      message: `确定删除「${playlist.name}」吗？歌曲文件不会被删除。`,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#FF4D4F',
        action: () => {
          this.deletePlaylist(playlist.id);
        }
      }
    });
  }

  private async deletePlaylist(id: string): Promise<void> {
    await PlaylistRepository.remove(id);
    promptAction.showToast({ message: '歌单已删除' });
    LibraryEvents.notify();
  }

  @Builder
  playlistMoreMenu(playlist: PlaylistInfo) {
    Menu() {
      MenuItem({ content: '播放全部' })
        .onClick(() => {
          void this.playPlaylist(playlist);
        })
      MenuItem({ content: '下一首播放' })
        .onClick(() => {
          void this.playNextPlaylist(playlist);
        })
      MenuItem({ content: '立即插播' })
        .onClick(() => {
          void this.insertAndPlayPlaylist(playlist);
        })
      MenuItem({ content: '添加到播放队列' })
        .onClick(() => {
          void this.addPlaylistToQueue(playlist);
        })
      MenuItem({ content: '重命名' })
        .onClick(() => this.openRenamePlaylistDialog(playlist))
      MenuItem({ content: '删除歌单' })
        .onClick(() => this.confirmDeletePlaylist(playlist))
    }
  }

  private async importMusic(): Promise<void> {
    if (this.importing) {
      return;
    }
    this.importing = true;
    this.importMessage = '准备导入…';
    try {
      const result: ImportResult = await ImportService.importFromPicker(
        (done: number, total: number, name: string) => {
          this.importMessage = total > 0 ? `正在导入 ${Math.min(done + 1, total)}/${total}` : '正在导入…';
        });
      promptAction.showToast({
        message: `导入 ${result.imported} 首，跳过重复 ${result.duplicated} 首，失败 ${result.failed} 首`
      });
      LibraryEvents.notify();
    } finally {
      this.importing = false;
      this.importMessage = '';
    }
  }

  @Builder
  headerView() {
    // 与播放队列 / 播放历史顶栏：标题 17 Medium，右侧说明 13。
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
      Text('音乐库')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
      Text(`${this.songTotal} 首`)
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 10, right: 4 })
    }
    .width('100%')
    .padding({ left: 8, right: 14, top: 10, bottom: 8 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  searchBar() {
    Search({ value: this.searchText, placeholder: '搜索歌曲、专辑、艺术家、歌单、歌词' })
      .height(38)
      .margin({ left: 16, right: 16, top: 4, bottom: 6 })
      .backgroundColor('#12000000')
      .placeholderFont({ size: 13 })
      .onChange((value: string) => {
        this.onSearchChange(value);
      })
  }

  @Builder
  emptyLibrary() {
    Column({ space: 12 }) {
      Text('曲库还是空的')
        .fontSize(15)
        .fontColor($r('app.color.text_secondary'))
      Button('导入本地音乐')
        .height(38)
        .fontSize(14)
        .onClick(() => {
          this.importMusic();
        })
    }
    .width('100%')
    .padding({ top: 60, bottom: 40 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  songsTab() {
    Column() {
      if (this.songs.length === 0) {
        this.emptyLibrary()
      } else {
        List() {
          ForEach(this.songs, (track: Track) => {
            ListItem() {
              SongRow({
                track: track,
                onTap: (item: Track) => {
                  this.playTrackFrom(this.songs, item);
                },
                onPlayNext: (item: Track) => this.playNext(item),
                onInsertAndPlay: (item: Track) => this.insertAndPlay(item),
                onAddToQueue: (item: Track) => this.addToQueue(item),
                onToggleFavorite: (item: Track) => {
                  this.toggleFavoriteOf(item);
                },
                onAddToPlaylist: (item: Track) => this.addToPlaylist(item)
              })
            }
          }, (track: Track) => `${track.id}_${track.favorite}_${track.rating}`)
          if (this.songs.length < this.songTotal) {
            ListItem() {
              Button('加载更多')
                .height(34)
                .fontSize(12)
                .backgroundColor('#1A000000')
                .fontColor($r('app.color.text_primary'))
                .margin({ top: 10, bottom: 10 })
                .onClick(() => {
                  this.loadSongs(false);
                })
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  albumsTab() {
    Column() {
      if (this.albums.length === 0) {
        this.emptyLibrary()
      } else {
        Grid() {
          ForEach(this.albums, (album: AlbumInfo) => {
            GridItem() {
              Column({ space: 6 }) {
                CoverImage({ path: album.coverPath, coverSize: 140, radius: 12 })
                  .onClick(() => this.openAlbum(album))

                Column({ space: 2 }) {
                  Text(album.name)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .textAlign(TextAlign.Center)
                    .width('100%')
                  Text(album.artist.length > 0 ? album.artist : '未知艺术家')
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .textAlign(TextAlign.Center)
                    .width('100%')
                }
                .width('100%')
                .alignItems(HorizontalAlign.Center)
                .bindMenu(this.albumMoreMenu(album))
              }
              .width('100%')
              .alignItems(HorizontalAlign.Center)
            }
          }, (album: AlbumInfo) => `${album.name}_${album.artist}`)
        }
        .columnsTemplate('1fr 1fr')
        .columnsGap(14)
        .rowsGap(18)
        .padding({ left: 18, right: 18, top: 8, bottom: 16 })
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  artistsTab() {
    Column() {
      if (this.artists.length === 0) {
        this.emptyLibrary()
      } else {
        List() {
          ForEach(this.artists, (artist: ArtistInfo) => {
            ListItem() {
              Row({ space: 12 }) {
                Row({ space: 12 }) {
                  CoverImage({ path: artist.coverPath, coverSize: 48, radius: 24 })
                  Column({ space: 3 }) {
                    Text(artist.name)
                      .fontSize(15)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(`${artist.trackCount} 首歌曲`)
                      .fontSize(11)
                      .fontColor($r('app.color.text_secondary'))
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .layoutWeight(1)
                .onClick(() => this.openArtist(artist))

                Stack() {
                  Image($r('app.media.ic_more_horiz'))
                    .width(22)
                    .height(22)
                    .fillColor($r('app.color.text_secondary'))
                    .draggable(false)
                }
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                .bindMenu(this.artistMoreMenu(artist))
              }
              .width('100%')
              .padding({ left: 16, right: 6, top: 8, bottom: 8 })
            }
          }, (artist: ArtistInfo) => artist.name)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  playlistsTab() {
    Column() {
      Row() {
        Text(`${this.playlists.length} 个歌单`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
        Blank()
        Button('新建歌单')
          .height(30)
          .fontSize(12)
          .backgroundColor('#1A5A7BFF')
          .fontColor(this.accentColor)
          .onClick(() => {
            this.createPlaylistDialog.open();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 6, bottom: 6 })

      if (this.playlists.length === 0) {
        Column({ space: 8 }) {
          Text('还没有歌单')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
          Text('点击右上角新建一个歌单')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .padding({ top: 50 })
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(this.playlists, (playlist: PlaylistInfo) => {
            ListItem() {
              Row({ space: 12 }) {
                Row({ space: 12 }) {
                  CoverImage({ path: playlist.coverPath, coverSize: 52, radius: 10 })
                  Column({ space: 3 }) {
                    Text(playlist.name)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(`${playlist.trackCount} 首歌曲 · ${Format.dateTime(playlist.updatedAt)}`)
                      .fontSize(11)
                      .fontColor($r('app.color.text_secondary'))
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .layoutWeight(1)
                .onClick(() => this.openPlaylist(playlist))

                Stack() {
                  Image($r('app.media.ic_more_horiz'))
                    .width(22)
                    .height(22)
                    .fillColor($r('app.color.text_secondary'))
                    .draggable(false)
                }
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                .bindMenu(this.playlistMoreMenu(playlist))
              }
              .width('100%')
              .padding({ left: 16, right: 6, top: 8, bottom: 8 })
            }
          }, (playlist: PlaylistInfo) => `${playlist.id}_${playlist.trackCount}_${playlist.updatedAt}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  favoritesTab() {
    Column() {
      if (this.favorites.length === 0) {
        this.emptyLibrary()
      } else {
        Row() {
          Text(`${this.favorites.length} 首收藏`)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
          Blank()
          Button('播放全部')
            .height(30)
            .fontSize(12)
            .backgroundColor('#1A5A7BFF')
            .fontColor(this.accentColor)
            .onClick(() => {
              this.playTrackFrom(this.favorites, this.favorites[0]);
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 6, bottom: 6 })

        List() {
          ForEach(this.favorites, (track: Track) => {
            ListItem() {
              SongRow({
                track: track,
                onTap: (item: Track) => {
                  this.playTrackFrom(this.favorites, item);
                },
                onPlayNext: (item: Track) => this.playNext(item),
              onInsertAndPlay: (item: Track) => this.insertAndPlay(item),
                onAddToQueue: (item: Track) => this.addToQueue(item),
                onToggleFavorite: (item: Track) => {
                  this.toggleFavoriteOf(item);
                },
                onAddToPlaylist: (item: Track) => this.addToPlaylist(item)
              })
            }
          }, (track: Track) => `${track.id}_${track.favorite}_${track.rating}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  ratedTab() {
    Column() {
      Row({ space: 8 }) {
        ForEach([5, 4, 3, 2, 1], (star: number) => {
          Text(`${star}★`)
            .fontSize(12)
            .fontColor(this.ratedMin === star ? '#FFFFFFFF' : $r('app.color.text_secondary'))
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(14)
            .backgroundColor(this.ratedMin === star ? this.accentColor : '#12000000')
            .onClick(() => {
              this.ratedMin = star;
              void this.loadRated();
            })
        }, (star: number) => `rate_${star}`)
        Blank()
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 6 })

      if (this.ratedTracks.length === 0) {
        Column() {
          Text(`没有 ≥ ${this.ratedMin} 星的歌曲`)
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Row() {
          Text(`${this.ratedTracks.length} 首`)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
          Blank()
          Button('播放全部')
            .height(30)
            .fontSize(12)
            .backgroundColor('#1A5A7BFF')
            .fontColor(this.accentColor)
            .onClick(() => {
              this.playTrackFrom(this.ratedTracks, this.ratedTracks[0]);
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 0, bottom: 6 })

        List() {
          ForEach(this.ratedTracks, (track: Track) => {
            ListItem() {
              SongRow({
                track: track,
                onTap: (item: Track) => {
                  this.playTrackFrom(this.ratedTracks, item);
                },
                onPlayNext: (item: Track) => this.playNext(item),
              onInsertAndPlay: (item: Track) => this.insertAndPlay(item),
                onAddToQueue: (item: Track) => this.addToQueue(item),
                onToggleFavorite: (item: Track) => {
                  this.toggleFavoriteOf(item);
                },
                onAddToPlaylist: (item: Track) => this.addToPlaylist(item)
              })
            }
          }, (track: Track) => `rated_${track.id}_${track.rating}_${track.favorite}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 4 })
  }

  @Builder
  searchResults() {
    List() {
      if (this.searchTracks.length === 0 && this.searchAlbums.length === 0 &&
        this.searchArtists.length === 0 && this.searchPlaylists.length === 0 &&
        this.searchLyrics.length === 0) {
        ListItem() {
          Column() {
            Text('没有找到相关内容')
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .padding({ top: 60 })
        }
      }
      if (this.searchTracks.length > 0) {
        ListItem() {
          this.sectionTitle(`歌曲 · ${this.searchTracks.length}`)
        }
        ForEach(this.searchTracks, (track: Track) => {
          ListItem() {
            SongRow({
              track: track,
              onTap: (item: Track) => {
                this.playTrackFrom(this.searchTracks, item);
              },
              onPlayNext: (item: Track) => this.playNext(item),
              onInsertAndPlay: (item: Track) => this.insertAndPlay(item),
                onAddToQueue: (item: Track) => this.addToQueue(item),
              onToggleFavorite: (item: Track) => {
                this.toggleFavoriteOf(item);
              },
              onAddToPlaylist: (item: Track) => this.addToPlaylist(item)
            })
          }
        }, (track: Track) => `search_${track.id}_${track.favorite}`)
      }
      if (this.searchAlbums.length > 0) {
        ListItem() {
          this.sectionTitle(`专辑 · ${this.searchAlbums.length}`)
        }
        ForEach(this.searchAlbums, (album: AlbumInfo) => {
          ListItem() {
            Row({ space: 12 }) {
              CoverImage({ path: album.coverPath, coverSize: 44, radius: 8 })
              Column({ space: 2 }) {
                Text(album.name)
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(album.artist.length > 0 ? album.artist : '未知艺术家')
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 6, bottom: 6 })
            .onClick(() => this.openAlbum(album))
          }
        }, (album: AlbumInfo) => `salbum_${album.name}_${album.artist}`)
      }
      if (this.searchArtists.length > 0) {
        ListItem() {
          this.sectionTitle(`艺术家 · ${this.searchArtists.length}`)
        }
        ForEach(this.searchArtists, (artist: ArtistInfo) => {
          ListItem() {
            Row({ space: 12 }) {
              CoverImage({ path: artist.coverPath, coverSize: 44, radius: 22 })
              Text(artist.name)
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)
              Text(`${artist.trackCount} 首`)
                .fontSize(11)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 6, bottom: 6 })
            .onClick(() => this.openArtist(artist))
          }
        }, (artist: ArtistInfo) => `sartist_${artist.name}`)
      }
      if (this.searchPlaylists.length > 0) {
        ListItem() {
          this.sectionTitle(`歌单 · ${this.searchPlaylists.length}`)
        }
        ForEach(this.searchPlaylists, (playlist: PlaylistInfo) => {
          ListItem() {
            Row({ space: 12 }) {
              CoverImage({ path: playlist.coverPath, coverSize: 44, radius: 8 })
              Column({ space: 2 }) {
                Text(playlist.name)
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(`${playlist.trackCount} 首`)
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
              }
              .layoutWeight(1)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 6, bottom: 6 })
            .onClick(() => this.openPlaylist(playlist))
          }
        }, (playlist: PlaylistInfo) => `spl_${playlist.id}`)
      }
      if (this.searchLyrics.length > 0) {
        ListItem() {
          this.sectionTitle(`歌词 · ${this.searchLyrics.length}`)
        }
        ForEach(this.searchLyrics, (hit: LyricSearchHit) => {
          ListItem() {
            Row({ space: 12 }) {
              CoverImage({ path: hit.coverPath, coverSize: 44, radius: 8 })
              Column({ space: 2 }) {
                Text(hit.title.length > 0 ? hit.title : '未知歌曲')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(hit.snippet.length > 0 ? hit.snippet :
                  (hit.artist.length > 0 ? hit.artist : '未知艺术家'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              .layoutWeight(1)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 6, bottom: 6 })
            .onClick(() => {
              void this.playLyricHit(hit);
            })
          }
        }, (hit: LyricSearchHit) => `sly_${hit.trackId}`)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  @Builder
  miniPlayerBar() {
    MiniPlayer({
      snapshot: this.player,
      contentShift: this.miniPlayerShift,
      onOpen: () => {
        // 启动页是正在播放，首页在其上；返回即可。
        router.back();
      }
    })
  }

  @Builder
  importOverlay() {
    Column({ space: 12 }) {
      LoadingProgress()
        .width(42)
        .height(42)
        .color('#FFFFFFFF')
      Text(this.importMessage)
        .fontSize(13)
        .fontColor('#FFFFFFFF')
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#99000000')
  }

  @Builder
  libraryHomeContent() {
    Column() {
      this.headerView()
      this.searchBar()
      if (this.searchText.trim().length > 0) {
        this.searchResults()
      } else {
        Tabs({ barPosition: BarPosition.Start }) {
          TabContent() {
            this.songsTab()
          }
          .tabBar('歌曲')

          TabContent() {
            this.albumsTab()
          }
          .tabBar('专辑')

          TabContent() {
            this.artistsTab()
          }
          .tabBar('艺术家')

          TabContent() {
            this.playlistsTab()
          }
          .tabBar('歌单')

          TabContent() {
            this.favoritesTab()
          }
          .tabBar('收藏')

          TabContent() {
            this.ratedTab()
          }
          .tabBar('评分')
        }
        .barMode(BarMode.Scrollable)
        .barHeight(40)
        .layoutWeight(1)
        .onChange((index: number) => {
          this.activeTab = index;
          this.ensureTab(index);
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  queueHomeContent() {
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
        Text('播放队列')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text('清空')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 10, right: 4 })
          .onClick(() => PlayerService.get().clearQueue())
      }
      .width('100%')
      .padding({ left: 8, right: 14, top: 10, bottom: 8 })

      QueuePanel({
        accentColor: this.accentColor,
        dark: false,
        showHeader: false
      })
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  historyHomeContent() {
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

      HistoryPanel()
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  private homeTabTextWidth(index: number): number {
    if (index === HOME_TAB_QUEUE) {
      return this.homeTabTextW1;
    }
    if (index === HOME_TAB_HISTORY) {
      return this.homeTabTextW2;
    }
    return this.homeTabTextW0;
  }

  private setHomeTabTextWidth(index: number, width: number): void {
    if (width <= 0) {
      return;
    }
    if (index === HOME_TAB_QUEUE) {
      if (Math.abs(this.homeTabTextW1 - width) > 0.5) {
        this.homeTabTextW1 = width;
      }
      return;
    }
    if (index === HOME_TAB_HISTORY) {
      if (Math.abs(this.homeTabTextW2 - width) > 0.5) {
        this.homeTabTextW2 = width;
      }
      return;
    }
    if (Math.abs(this.homeTabTextW0 - width) > 0.5) {
      this.homeTabTextW0 = width;
    }
  }

  private selectHomeTab(index: number): void {
    this.homeTab = index;
    this.homeTabsController.changeIndex(index);
  }

  /**
   * 自绘主 Tab：指示条在文字上方贴顶缘，宽度用 onAreaChange 对齐文字。
   * 不用系统 tabBar——BarPosition.End 会把自定义内容方向搞反，且会撑满整格。
   */
  @Builder
  homeTabBarItem(title: string, index: number) {
    Column({ space: 4 }) {
      Row()
        .width(this.homeTabTextWidth(index) > 0 ? this.homeTabTextWidth(index) : 1)
        .height(2)
        .backgroundColor(this.homeTab === index ? this.accentColor : Color.Transparent)
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.homeTab === index ? this.accentColor : $r('app.color.text_secondary'))
        .onAreaChange((_old: Area, area: Area) => {
          this.setHomeTabTextWidth(index, Number(area.width));
        })
    }
    .layoutWeight(1)
    .height(42)
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 4, bottom: 4 })
    .onClick(() => {
      this.selectHomeTab(index);
    })
  }

  @Builder
  homeTabBar() {
    Row() {
      this.homeTabBarItem('音乐库', HOME_TAB_LIBRARY)
      this.homeTabBarItem('播放队列', HOME_TAB_QUEUE)
      this.homeTabBarItem('播放历史', HOME_TAB_HISTORY)
    }
    .width('100%')
    .height(42)
    .backgroundColor($r('app.color.page_background'))
  }

  build() {
    Stack() {
      Column() {
        // 隐藏系统 TabBar，在下方自绘（指示条位置/宽度可控）。
        Tabs({
          barPosition: BarPosition.Start,
          controller: this.homeTabsController,
          index: this.homeTab
        }) {
          TabContent() {
            this.libraryHomeContent()
          }
          .tabBar('')

          TabContent() {
            this.queueHomeContent()
          }
          .tabBar('')

          TabContent() {
            this.historyHomeContent()
          }
          .tabBar('')
        }
        .vertical(false)
        .barMode(BarMode.Fixed)
        .barHeight(0)
        .animationDuration(200)
        .layoutWeight(1)
        .onChange((index: number) => {
          this.homeTab = index;
        })

        this.homeTabBar()

        if (this.player.track !== null) {
          Column() {
            this.miniPlayerBar()
          }
          .width('100%')
          .backgroundColor('#FF12141A')
          .clip(false)
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.page_background'))

      if (this.importing) {
        this.importOverlay()
      }

      AppSideMenu({
        open: $menuOpen,
        current: this.menuPage
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}
