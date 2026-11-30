import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';
import { Track } from '../model/Track';
import { PlayerSnapshot, PlayerStatus, RepeatMode, PlayerListener } from '../model/PlayerTypes';
import { LyricDocument } from '../model/Lyric';
import { TrackRepository } from '../db/TrackRepository';
import { AppSettings } from '../common/AppSettings';
import { AppStateRepository } from '../db/AppStateRepository';
import { MusicDatabase } from '../db/MusicDatabase';
import { SessionService, SessionCallbacks } from './SessionService';
import { BackgroundService } from './BackgroundService';
import { LyricService } from './LyricService';
import { LrcParser } from './LrcParser';
import { LyricAutoSearchService } from './LyricAutoSearchService';
import { AlbumArtAutoDownloadService } from './AlbumArtAutoDownloadService';
import { CoverEvents } from './CoverEvents';
import { CoverService } from './CoverService';
import { LibraryEvents } from './LibraryEvents';

const TAG = 'PlayerService';
const KEY_QUEUE = 'player.queue';
const KEY_INDEX = 'player.index';
const KEY_CURRENT_ID = 'player.current_id';
const KEY_POSITION = 'player.position';
const KEY_SHUFFLE = 'player.shuffle';
const KEY_REPEAT = 'player.repeat';
const KEY_MODE_LEGACY = 'player.mode';
const KEY_VOLUME = 'player.volume';
const SAVE_EVERY_TICKS = 15;

/**
 * 播放器核心：AVPlayer 播放、播放队列、播放模式、状态恢复、系统媒体会话。
 */
export class PlayerService {
  private static instance: PlayerService | null = null;

  static get(): PlayerService {
    if (PlayerService.instance === null) {
      PlayerService.instance = new PlayerService();
    }
    return PlayerService.instance;
  }

  private context: common.UIAbilityContext | null = null;
  private session: SessionService = new SessionService();
  private player: media.AVPlayer | null = null;
  private playerPromise: Promise<media.AVPlayer> | null = null;
  private openedFd: number = -1;
  private queue: Track[] = [];
  private currentIndex: number = -1;
  private status: PlayerStatus = PlayerStatus.IDLE;
  private positionMs: number = 0;
  private durationMs: number = 0;
  private shuffleEnabled: boolean = false;
  private repeatMode: RepeatMode = RepeatMode.ALL;
  private volume: number = 1.0;
  private listeners: PlayerListener[] = [];
  private loadToken: number = 0;
  private recorded: boolean = false;
  private artwork: image.PixelMap | null = null;
  private lyricDocument: LyricDocument | null = null;
  private lyricIndex: number = -2;
  private saveTicks: number = 0;
  private initialized: boolean = false;
  private completing: boolean = false;
  private resumeAfterInterrupt: boolean = false;
  private routingManager: audio.AudioRoutingManager | null = null;
  private deviceChangeCallback: ((action: audio.DeviceChangeAction) => void) | null = null;
  private appInForeground: boolean = true;
  private desktopLyricWanted: boolean = false;
  // waitForState 挂起时的期望状态；不能再额外 on/off stateChange（官方：多次 on 仅最后一次生效，off 会清空全部回调）。
  private stateWaitExpected: media.AVPlayerState | null = null;
  private stateWaitResolve: (() => void) | null = null;
  private stateWaitReject: ((error: Error) => void) | null = null;
  private stateWaitTimer: number = -1;

  async init(context: common.UIAbilityContext): Promise<void> {
    if (this.initialized) {
      return;
    }
    this.context = context;
    await MusicDatabase.ready(context);
    this.bindOutputDeviceListener();
    const callbacks = new SessionCallbacks();
    callbacks.onPlay = () => {
      this.resume().catch((error: Error) => Logger.error(TAG, `session play failed: ${error.message}`));
    };
    callbacks.onPause = () => {
      this.pause().catch((error: Error) => Logger.error(TAG, `session pause failed: ${error.message}`));
    };
    callbacks.onStop = () => {
      this.stop().catch((error: Error) => Logger.error(TAG, `session stop failed: ${error.message}`));
    };
    callbacks.onNext = () => {
      this.next().catch((error: Error) => Logger.error(TAG, `session next failed: ${error.message}`));
    };
    callbacks.onPrevious = () => {
      this.previous().catch((error: Error) => Logger.error(TAG, `session prev failed: ${error.message}`));
    };
    callbacks.onSeek = (positionMs: number) => {
      this.seek(positionMs);
    };
    callbacks.onLoopMode = (shuffle: boolean, repeatMode: RepeatMode) => {
      this.setShuffle(shuffle);
      this.setRepeatMode(repeatMode);
    };
    await this.session.init(context, callbacks);
    await this.restore();
    this.desktopLyricWanted = await AppSettings.desktopLyricEnabled();
    await this.refreshDesktopLyric();
    CoverEvents.subscribe((trackId: string) => {
      void this.reloadCover(trackId);
    });
    this.initialized = true;
  }

  isDesktopLyricSupported(): boolean {
    return this.session.isDesktopLyricSupported();
  }

  async setDesktopLyricEnabled(on: boolean): Promise<void> {
    this.desktopLyricWanted = on;
    await AppSettings.setDesktopLyricEnabled(on);
    await this.refreshDesktopLyric();
  }

  /** 前后台切换时：前台隐藏桌面歌词，后台（且用户开启）再显示。 */
  async onAppForegroundChanged(foreground: boolean): Promise<void> {
    this.appInForeground = foreground;
    await this.refreshDesktopLyric();
  }

  private async refreshDesktopLyric(): Promise<void> {
    // 系统桌面歌词只认带时间戳的简单 LRC；纯文本/无同步歌词即使 App 内能看也不下发。
    const hasSyncedLyric: boolean = this.lyricDocument !== null && this.lyricDocument.synced &&
      this.lyricDocument.lines.length > 0;
    const visible: boolean = this.desktopLyricWanted && !this.appInForeground && hasSyncedLyric;
    await this.session.applyDesktopLyric(this.desktopLyricWanted, visible);
  }

  async restore(): Promise<void> {
    try {
      const queueJson: string = await AppStateRepository.get(KEY_QUEUE);
      const idText: string = await AppStateRepository.get(KEY_INDEX);
      const currentId: string = await AppStateRepository.get(KEY_CURRENT_ID);
      const positionText: string = await AppStateRepository.get(KEY_POSITION);
      const shuffleText: string = await AppStateRepository.get(KEY_SHUFFLE);
      const repeatText: string = await AppStateRepository.get(KEY_REPEAT);
      const legacyMode: string = await AppStateRepository.get(KEY_MODE_LEGACY);
      const volumeText: string = await AppStateRepository.get(KEY_VOLUME);
      this.positionMs = PlayerService.parseInt(positionText, 0);
      this.shuffleEnabled = shuffleText === 'true';
      this.repeatMode = PlayerService.parseRepeat(repeatText);
      if (shuffleText.length === 0 && repeatText.length === 0 && legacyMode.length > 0) {
        // 兼容旧版本保存的单一播放模式。
        this.shuffleEnabled = legacyMode === 'shuffle';
        this.repeatMode = PlayerService.parseLegacyMode(legacyMode);
      }
      this.volume = PlayerService.parseVolume(volumeText);
      if (queueJson.length === 0) {
        this.emit();
        return;
      }
      const ids: string[] = JSON.parse(queueJson) as string[];
      if (ids.length === 0) {
        this.emit();
        return;
      }
      const tracks: Track[] = await TrackRepository.getByIds(ids);
      if (tracks.length === 0) {
        this.emit();
        return;
      }
      this.queue = tracks;
      let restoredIndex: number = -1;
      if (currentId.length > 0) {
        for (let i = 0; i < tracks.length; i++) {
          if (tracks[i].id === currentId) {
            restoredIndex = i;
            break;
          }
        }
      }
      if (restoredIndex < 0) {
        restoredIndex = PlayerService.parseInt(idText, 0);
      }
      this.currentIndex = Math.min(Math.max(restoredIndex, 0), tracks.length - 1);
      const track: Track = tracks[this.currentIndex];
      this.durationMs = track.duration;
      this.positionMs = Math.min(this.positionMs, this.durationMs > 0 ? this.durationMs : this.positionMs);
      this.status = PlayerStatus.PAUSED;
      this.recorded = false;
      this.emit();
      this.refreshSessionMetadata(track);
    } catch (error) {
      Logger.error(TAG, `restore failed: ${JSON.stringify(error)}`);
    }
  }

  subscribe(listener: PlayerListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unsubscribe(listener: PlayerListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  snapshot(): PlayerSnapshot {
    const snapshot = new PlayerSnapshot();
    const track: Track | null = this.currentTrack();
    snapshot.track = track;
    snapshot.status = this.status;
    snapshot.position = this.positionMs;
    snapshot.duration = this.durationMs > 0 ? this.durationMs : (track === null ? 0 : track.duration);
    snapshot.shuffle = this.shuffleEnabled;
    snapshot.repeatMode = this.repeatMode;
    snapshot.volume = this.volume;
    snapshot.queueLength = this.queue.length;
    snapshot.queueIndex = this.currentIndex;
    snapshot.favorite = track === null ? false : track.favorite;
    snapshot.rating = track === null ? 0 : track.rating;
    return snapshot;
  }

  currentTrack(): Track | null {
    if (this.currentIndex < 0 || this.currentIndex >= this.queue.length) {
      return null;
    }
    return this.queue[this.currentIndex];
  }

  queueTracks(): Track[] {
    return this.queue.slice(0);
  }

  isShuffleEnabled(): boolean {
    return this.shuffleEnabled;
  }

  getRepeatMode(): RepeatMode {
    return this.repeatMode;
  }

  async playFromList(tracks: Track[], index: number): Promise<void> {
    if (index < 0 || index >= tracks.length) {
      return;
    }
    this.queue = tracks.slice(0);
    this.currentIndex = index;
    this.positionMs = 0;
    this.recorded = false;
    await this.loadCurrent(true, 0);
    this.saveState();
  }

  async toggle(): Promise<void> {
    let track: Track | null = this.currentTrack();
    if (track === null) {
      const all: Track[] = await TrackRepository.all();
      if (all.length === 0) {
        return;
      }
      this.queue = all;
      this.currentIndex = 0;
      await this.loadCurrent(true, 0);
      return;
    }
    if (this.status === PlayerStatus.PLAYING) {
      await this.pause();
      return;
    }
    if (this.player !== null && this.player.state === 'paused') {
      await this.player.play();
      this.status = PlayerStatus.PLAYING;
      this.emit();
      this.saveState();
      return;
    }
    await this.loadCurrent(true, this.positionMs);
  }

  async resume(): Promise<void> {
    if (this.status === PlayerStatus.PLAYING) {
      return;
    }
    if (this.player !== null && this.player.state === 'paused') {
      await this.player.play();
      this.status = PlayerStatus.PLAYING;
      this.emit();
      this.saveState();
      return;
    }
    await this.loadCurrent(true, this.positionMs);
  }

  async pause(): Promise<void> {
    if (this.player !== null && this.player.state === 'playing') {
      try {
        await this.player.pause();
      } catch (error) {
        Logger.warn(TAG, `pause failed: ${JSON.stringify(error)}`);
      }
    }
    if (this.status === PlayerStatus.PLAYING) {
      this.status = PlayerStatus.PAUSED;
    }
    this.emit();
    this.saveState();
  }

  async stop(): Promise<void> {
    if (this.player !== null) {
      try {
        await this.player.stop();
      } catch (error) {
        Logger.warn(TAG, 'stop failed');
      }
    }
    this.status = PlayerStatus.PAUSED;
    this.positionMs = 0;
    this.emit();
    this.saveState();
  }

  async next(): Promise<void> {
    if (this.queue.length === 0 || this.status === PlayerStatus.LOADING) {
      return;
    }
    let target: number = this.computeNextIndex(true);
    if (target < 0) {
      return;
    }
    this.currentIndex = target;
    this.recorded = false;
    await this.loadCurrent(true, 0);
  }

  async previous(): Promise<void> {
    if (this.queue.length === 0) {
      return;
    }
    if (this.positionMs > 3000 && this.status !== PlayerStatus.LOADING) {
      this.seek(0);
      return;
    }
    let target: number = this.currentIndex - 1;
    if (target < 0) {
      target = this.queue.length - 1;
    }
    if (this.shuffleEnabled && this.queue.length > 1) {
      target = this.randomIndex();
    }
    this.currentIndex = target;
    this.recorded = false;
    await this.loadCurrent(true, 0);
  }

  seek(positionMs: number): void {
    const max: number = this.durationMs > 0 ? this.durationMs : positionMs;
    const target: number = Math.min(Math.max(positionMs, 0), max);
    this.positionMs = target;
    if (this.player !== null) {
      const state: string = this.player.state;
      if (state === 'prepared' || state === 'paused' || state === 'playing' || state === 'completed') {
        this.player.seek(target);
      }
    }
    this.emit();
    this.savePosition();
  }

  setVolume(volume: number): void {
    this.volume = Math.min(1, Math.max(0, volume));
    if (this.player !== null) {
      this.player.setVolume(this.volume);
    }
    this.emit();
    this.saveState();
  }

  toggleShuffle(): boolean {
    this.shuffleEnabled = !this.shuffleEnabled;
    this.emit();
    this.saveState();
    return this.shuffleEnabled;
  }

  setShuffle(enabled: boolean): void {
    if (this.shuffleEnabled === enabled) {
      return;
    }
    this.shuffleEnabled = enabled;
    this.emit();
    this.saveState();
  }

  cycleRepeatMode(): RepeatMode {
    switch (this.repeatMode) {
      case RepeatMode.ALL:
        this.repeatMode = RepeatMode.ONE;
        break;
      case RepeatMode.ONE:
        this.repeatMode = RepeatMode.OFF;
        break;
      default:
        this.repeatMode = RepeatMode.ALL;
        break;
    }
    this.emit();
    this.saveState();
    return this.repeatMode;
  }

  setRepeatMode(mode: RepeatMode): void {
    if (this.repeatMode === mode) {
      return;
    }
    this.repeatMode = mode;
    this.emit();
    this.saveState();
  }

  async toggleFavorite(): Promise<void> {
    const track: Track | null = this.currentTrack();
    if (track === null) {
      return;
    }
    track.favorite = !track.favorite;
    await TrackRepository.setFavorite(track.id, track.favorite);
    await this.session.setFavorite(track.favorite);
    this.emit();
    LibraryEvents.notify();
  }

  async setRating(rating: number): Promise<void> {
    const track: Track | null = this.currentTrack();
    if (track === null) {
      return;
    }
    track.rating = rating;
    if (rating >= 4) {
      track.favorite = true;
    }
    await TrackRepository.setRating(track.id, rating);
    if (rating >= 4) {
      await this.session.setFavorite(true);
    }
    this.emit();
    LibraryEvents.notify();
  }

  /**
   * 列表里修改收藏/评分后，让播放队列中的同一首歌保持一致。
   */
  syncFavorite(trackId: string, favorite: boolean): void {
    let changed: boolean = false;
    for (const track of this.queue) {
      if (track.id === trackId && track.favorite !== favorite) {
        track.favorite = favorite;
        changed = true;
      }
    }
    if (changed) {
      this.emit();
    }
  }

  syncRating(trackId: string, rating: number): void {
    let changed: boolean = false;
    for (const track of this.queue) {
      if (track.id === trackId && track.rating !== rating) {
        track.rating = rating;
        changed = true;
      }
    }
    if (changed) {
      this.emit();
    }
  }

  enqueueNext(track: Track): void {
    this.enqueueNextMany([track]);
  }

  /** 按顺序插入到当前曲之后（下一首起播放）。 */
  enqueueNextMany(tracks: Track[]): void {
    if (tracks.length === 0) {
      return;
    }
    if (this.currentIndex < 0 || this.queue.length === 0) {
      this.queue = tracks.slice(0);
      this.currentIndex = 0;
    } else {
      for (let i = 0; i < tracks.length; i++) {
        this.queue.splice(this.currentIndex + 1 + i, 0, tracks[i]);
      }
    }
    this.emit();
    this.saveState();
  }

  /**
   * 临时插播：插入当前曲之后并立即播放，不整表替换队列。
   */
  async insertAndPlay(track: Track): Promise<void> {
    await this.insertAndPlayMany([track]);
  }

  /** 插入多首到当前曲之后，并从第一首开始播放。 */
  async insertAndPlayMany(tracks: Track[]): Promise<void> {
    if (tracks.length === 0) {
      return;
    }
    if (this.currentIndex < 0 || this.queue.length === 0) {
      this.queue = tracks.slice(0);
      this.currentIndex = 0;
    } else {
      for (let i = 0; i < tracks.length; i++) {
        this.queue.splice(this.currentIndex + 1 + i, 0, tracks[i]);
      }
      this.currentIndex = this.currentIndex + 1;
    }
    this.recorded = false;
    this.emit();
    this.saveState();
    await this.loadCurrent(true, 0);
  }

  appendToQueue(track: Track): void {
    this.appendToQueueMany([track]);
  }

  appendToQueueMany(tracks: Track[]): void {
    if (tracks.length === 0) {
      return;
    }
    for (let i = 0; i < tracks.length; i++) {
      this.queue.push(tracks[i]);
    }
    if (this.currentIndex < 0) {
      this.currentIndex = 0;
    }
    this.emit();
    this.saveState();
  }

  async playAtQueueIndex(index: number): Promise<void> {
    if (index < 0 || index >= this.queue.length) {
      return;
    }
    // 点选当前曲且播放器仍可用：未在播放时直接 play，避免无意义的重新加载。
    if (index === this.currentIndex && this.player !== null) {
      const state: string = this.player.state;
      if (state === 'playing') {
        return;
      }
      if (state === 'paused' || state === 'prepared' || state === 'completed') {
        try {
          await this.player.play();
          this.status = PlayerStatus.PLAYING;
          this.recordPlay(this.queue[index]);
          if (this.context !== null) {
            await BackgroundService.start(this.context);
          }
          this.emit();
          this.saveState();
          return;
        } catch (error) {
          Logger.warn(TAG, `resume current queue item failed: ${JSON.stringify(error)}`);
          // 回退到完整加载流程。
        }
      }
    }
    this.currentIndex = index;
    this.recorded = false;
    // 无论当前是暂停还是停止，点选队列歌曲都自动开始播放。
    await this.loadCurrent(true, 0);
  }

  removeQueueAt(index: number): void {
    if (index < 0 || index >= this.queue.length) {
      return;
    }
    const removingCurrent: boolean = index === this.currentIndex;
    this.queue.splice(index, 1);
    if (this.queue.length === 0) {
      this.currentIndex = -1;
      this.status = PlayerStatus.IDLE;
      this.positionMs = 0;
      this.durationMs = 0;
      this.releasePlayer();
    } else if (removingCurrent) {
      this.currentIndex = Math.min(index, this.queue.length - 1);
      this.status = PlayerStatus.PAUSED;
      this.positionMs = 0;
      this.releasePlayer();
    } else if (index < this.currentIndex) {
      this.currentIndex--;
    }
    this.emit();
    this.saveState();
  }

  moveQueueItem(from: number, to: number): void {
    if (from < 0 || to < 0 || from >= this.queue.length || to >= this.queue.length || from === to) {
      return;
    }
    const moved: Track = this.queue[from];
    this.queue.splice(from, 1);
    this.queue.splice(to, 0, moved);
    if (this.currentIndex === from) {
      this.currentIndex = to;
    } else if (from < this.currentIndex && to >= this.currentIndex) {
      this.currentIndex--;
    } else if (from > this.currentIndex && to <= this.currentIndex) {
      this.currentIndex++;
    }
    this.emit();
    this.saveState();
  }

  clearQueue(): void {
    this.queue = [];
    this.currentIndex = -1;
    this.status = PlayerStatus.IDLE;
    this.positionMs = 0;
    this.durationMs = 0;
    this.releasePlayer();
    this.emit();
    this.saveState();
  }

  saveCurrentState(): void {
    this.saveState();
  }

  async release(): Promise<void> {
    this.saveState();
    if (this.context !== null) {
      await BackgroundService.stop(this.context);
    }
    await this.releasePlayer();
    await this.session.destroy();
    if (this.artwork !== null) {
      await this.artwork.release();
      this.artwork = null;
    }
  }

  private async loadCurrent(autoPlay: boolean, startMs: number): Promise<void> {
    const track: Track | null = this.currentTrack();
    if (track === null) {
      return;
    }
    this.loadToken++;
    const token: number = this.loadToken;
    this.status = PlayerStatus.LOADING;
    this.positionMs = startMs;
    this.durationMs = track.duration;
    this.lyricDocument = null;
    this.lyricIndex = -2;
    this.emit();
    this.refreshSessionMetadata(track);
    // 无歌词时后台自动搜索；结果缓存 30 天，匹配度达标才下载。
    void LyricAutoSearchService.tryForTrack(track);
    // 无封面时后台自动搜索下载（MusicBrainz → 国内源），30 天内同查询不重试。
    AlbumArtAutoDownloadService.tryForTrack(track);

    const player: media.AVPlayer = await this.ensurePlayer();
    if (token !== this.loadToken) {
      return;
    }
    try {
      if (player.state !== 'idle' && player.state !== 'released') {
        await player.reset();
      }
      this.closeFd();
      // 局域网同步曲目尚未落盘：不要标 missing，否则永远进不了下载队列。
      if (track.filePath.length === 0) {
        Logger.warn(TAG,
          track.syncFileId.length > 0
            ? `play skipped: audio not downloaded yet id=${track.id}`
            : `play skipped: empty file path id=${track.id}`);
        this.status = PlayerStatus.ERROR;
        this.emit();
        return;
      }
      if (!fs.accessSync(track.filePath)) {
        // 仅对「曾经有路径但文件丢了」标 missing；仍保留 sync_file_id 以便重新下载。
        if (track.syncFileId.length === 0) {
          await TrackRepository.setMissing(track.id);
        } else {
          await TrackRepository.setFilePath(track.id, '', track.fileSize);
        }
        Logger.error(TAG, `file missing: ${track.filePath}`);
        this.status = PlayerStatus.ERROR;
        this.emit();
        LibraryEvents.notify();
        return;
      }
      const file: fs.File = fs.openSync(track.filePath, fs.OpenMode.READ_ONLY);
      this.openedFd = file.fd;
      const stat: fs.Stat = fs.statSync(file.fd);
      player.fdSrc = { fd: file.fd, offset: 0, length: stat.size };
      await this.waitForState('initialized');
      if (token !== this.loadToken) {
        return;
      }
      await player.prepare();
      if (token !== this.loadToken) {
        return;
      }
      if (player.duration > 0) {
        this.durationMs = player.duration;
      }
      player.setVolume(this.volume);
      if (startMs > 0) {
        player.seek(startMs);
      }
      if (autoPlay) {
        await player.play();
        if (token !== this.loadToken) {
          return;
        }
        this.status = PlayerStatus.PLAYING;
        this.recordPlay(track);
        if (this.context !== null) {
          await BackgroundService.start(this.context);
        }
      } else {
        this.status = PlayerStatus.PAUSED;
      }
      this.emit();
      this.saveState();
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      this.closeFd();
      const businessError = error as BusinessError;
      Logger.error(TAG, `load failed: ${businessError.code} ${businessError.message}`);
      this.status = PlayerStatus.ERROR;
      this.emit();
    }
  }

  private async ensurePlayer(): Promise<media.AVPlayer> {
    if (this.player !== null && this.player.state !== 'released') {
      return this.player;
    }
    if (this.playerPromise !== null) {
      return this.playerPromise;
    }
    const promise: Promise<media.AVPlayer> = this.createPlayer();
    this.playerPromise = promise;
    try {
      return await promise;
    } finally {
      this.playerPromise = null;
    }
  }

  private async createPlayer(): Promise<media.AVPlayer> {
    const player: media.AVPlayer = await media.createAVPlayer();
    player.on('stateChange', (state: media.AVPlayerState) => this.onStateChange(state));
    player.on('timeUpdate', (time: number) => this.onTimeUpdate(time));
    player.on('error', (error: BusinessError) => this.onError(error));
    player.on('audioInterrupt', (event: audio.InterruptEvent) => this.onInterrupt(event));
    this.player = player;
    return player;
  }

  private onStateChange(state: media.AVPlayerState): void {
    // 先兑现 waitForState，保持唯一的 stateChange 监听不被替换/清空。
    this.notifyStateWait(state);
    switch (state) {
      case 'playing':
        this.status = PlayerStatus.PLAYING;
        this.emit();
        break;
      case 'paused':
        if (this.status === PlayerStatus.PLAYING) {
          this.status = PlayerStatus.PAUSED;
          this.emit();
          this.saveState();
        }
        break;
      case 'completed':
        this.handleCompleted().catch((error: Error) => {
          Logger.warn(TAG, `handle completed failed: ${error.message}`);
        });
        break;
      case 'error':
        this.status = PlayerStatus.ERROR;
        this.emit();
        break;
      default:
        break;
    }
  }

  private onTimeUpdate(time: number): void {
    if (this.status !== PlayerStatus.PLAYING && this.status !== PlayerStatus.PAUSED) {
      return;
    }
    this.positionMs = time;
    this.updateSessionLyric();
    this.saveTicks++;
    if (this.saveTicks >= SAVE_EVERY_TICKS) {
      this.saveTicks = 0;
      this.savePosition();
    }
    this.emit();
  }

  private onError(error: BusinessError): void {
    Logger.error(TAG, `AVPlayer error: ${error.code} ${error.message}`);
    this.status = PlayerStatus.ERROR;
    this.emit();
  }

  private onInterrupt(event: audio.InterruptEvent): void {
    if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
      event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) {
      this.resumeAfterInterrupt = event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE;
      this.pause().catch((error: Error) => Logger.warn(TAG, `interrupt pause failed: ${error.message}`));
    } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME && this.resumeAfterInterrupt) {
      this.resumeAfterInterrupt = false;
      this.resume().catch((error: Error) => Logger.warn(TAG, `interrupt resume failed: ${error.message}`));
    }
  }

  /** 监听耳机/蓝牙等输出设备拔插：断开时暂停，避免外放突兀。 */
  private bindOutputDeviceListener(): void {
    try {
      const manager: audio.AudioManager = audio.getAudioManager();
      this.routingManager = manager.getRoutingManager();
      this.deviceChangeCallback = (action: audio.DeviceChangeAction) => {
        this.onOutputDeviceChange(action);
      };
      this.routingManager.on('deviceChange', audio.DeviceFlag.OUTPUT_DEVICES_FLAG, this.deviceChangeCallback);
    } catch (error) {
      const err = error as BusinessError;
      Logger.warn(TAG, `bind output device listener failed: ${err.code} ${err.message}`);
    }
  }

  private onOutputDeviceChange(action: audio.DeviceChangeAction): void {
    if (action.type !== audio.DeviceChangeType.DISCONNECT) {
      return;
    }
    if (this.status !== PlayerStatus.PLAYING) {
      return;
    }
    const devices = action.deviceDescriptors;
    let shouldPause = false;
    for (let i = 0; i < devices.length; i++) {
      const deviceType: audio.DeviceType = devices[i].deviceType;
      if (deviceType === audio.DeviceType.WIRED_HEADSET ||
        deviceType === audio.DeviceType.WIRED_HEADPHONES ||
        deviceType === audio.DeviceType.USB_HEADSET ||
        deviceType === audio.DeviceType.BLUETOOTH_A2DP ||
        deviceType === audio.DeviceType.BLUETOOTH_SCO) {
        shouldPause = true;
        break;
      }
    }
    if (!shouldPause) {
      return;
    }
    this.resumeAfterInterrupt = false;
    this.pause().catch((error: Error) => Logger.warn(TAG, `device disconnect pause failed: ${error.message}`));
  }

  private async handleCompleted(): Promise<void> {
    if (this.completing) {
      return;
    }
    this.completing = true;
    try {
      if (this.queue.length === 0) {
        return;
      }
      if (this.repeatMode === RepeatMode.ONE) {
        // 重新走一遍加载流程，避免在 completed 状态下依赖 seek 与 play 的时序。
        await this.loadCurrent(true, 0);
        return;
      }
      const target: number = this.computeNextIndex(false);
      if (target < 0) {
        this.status = PlayerStatus.PAUSED;
        this.positionMs = 0;
        this.emit();
        this.saveState();
        return;
      }
      this.currentIndex = target;
      this.recorded = false;
      await this.loadCurrent(true, 0);
    } finally {
      this.completing = false;
    }
  }

  private computeNextIndex(manual: boolean): number {
    if (this.queue.length === 0) {
      return -1;
    }
    if (this.shuffleEnabled && this.queue.length > 1) {
      return this.randomIndex();
    }
    if (this.currentIndex + 1 < this.queue.length) {
      return this.currentIndex + 1;
    }
    if (this.repeatMode === RepeatMode.OFF && !manual) {
      return -1;
    }
    return 0;
  }

  private randomIndex(): number {
    if (this.queue.length <= 1) {
      return this.currentIndex;
    }
    let candidate: number = this.currentIndex;
    while (candidate === this.currentIndex) {
      candidate = Math.floor(Math.random() * this.queue.length);
    }
    return candidate;
  }

  private recordPlay(track: Track): void {
    if (this.recorded) {
      return;
    }
    this.recorded = true;
    const now: number = Date.now();
    track.playCount++;
    track.lastPlayed = now;
    TrackRepository.recordPlay(track.id, now)
      .catch((error: Error) => Logger.warn(TAG, `record play failed: ${error.message}`));
  }

  /** 歌词导入/下载后刷新缓存与 AVSession。 */
  async reloadLyrics(trackId: string): Promise<void> {
    LyricService.clearCache(trackId);
    const track: Track | null = this.currentTrack();
    if (track === null || track.id !== trackId) {
      return;
    }
    this.lyricIndex = -2;
    await this.refreshSessionMetadata(track);
    this.updateSessionLyric();
  }

  /** 封面下载后更新队列里的 coverPath，并刷新播放页 / AVSession。 */
  async reloadCover(trackId: string): Promise<void> {
    const fresh: Track | null = await TrackRepository.getById(trackId);
    if (fresh === null) {
      return;
    }
    for (let i = 0; i < this.queue.length; i++) {
      if (this.queue[i].id === trackId) {
        this.queue[i].coverPath = fresh.coverPath;
      }
    }
    this.emit();
    const cur: Track | null = this.currentTrack();
    if (cur !== null && cur.id === trackId) {
      await this.refreshSessionMetadata(cur);
    }
  }

  private async refreshSessionMetadata(track: Track): Promise<void> {
    try {
      const document: LyricDocument = await LyricService.load(track.id);
      const current: Track | null = this.currentTrack();
      if (current === null || current.id !== track.id) {
        return;
      }
      this.lyricDocument = document;
      const art: image.PixelMap | null = await CoverService.loadPixelMap(track.coverPath, 512);
      const latest: Track | null = this.currentTrack();
      if (latest === null || latest.id !== track.id) {
        if (art !== null) {
          await art.release();
        }
        return;
      }
      const previousArtwork: image.PixelMap | null = this.artwork;
      this.artwork = art;
      // 不要直接传 raw：双语重复时间戳 / Enhanced 逐字标签会导致系统桌面歌词解析失败。
      await this.session.setMetadata(track, art, LrcParser.toSimpleLrc(document));
      await this.refreshDesktopLyric();
      if (previousArtwork !== null) {
        await previousArtwork.release();
      }
    } catch (error) {
      Logger.warn(TAG, `refresh session metadata failed: ${JSON.stringify(error)}`);
    }
  }

  private updateSessionLyric(): void {
    if (this.lyricDocument === null) {
      return;
    }
    const index: number = LyricService.currentIndex(this.lyricDocument, this.positionMs);
    if (index === this.lyricIndex) {
      return;
    }
    this.lyricIndex = index;
    const text: string = index >= 0 && index < this.lyricDocument.lines.length ?
      this.lyricDocument.lines[index].text : '';
    this.session.setSingleLyric(text).catch((error: Error) => Logger.warn(TAG, `set lyric failed: ${error.message}`));
  }

  private emit(): void {
    const snapshot: PlayerSnapshot = this.snapshot();
    const listeners: PlayerListener[] = this.listeners.slice(0);
    for (const listener of listeners) {
      try {
        listener(snapshot);
      } catch (error) {
        Logger.warn(TAG, 'player listener failed');
      }
    }
    const track: Track | null = snapshot.track;
    this.session.updateState(snapshot.status, snapshot.position, snapshot.duration,
      snapshot.shuffle, snapshot.repeatMode, track === null ? false : track.favorite)
      .catch((error: Error) => Logger.warn(TAG, `update session state failed: ${error.message}`));
  }

  private saveState(): void {
    if (this.context === null) {
      return;
    }
    const ids: string[] = this.queue.map((track: Track): string => track.id);
    AppStateRepository.set(KEY_QUEUE, JSON.stringify(ids))
      .catch((error: Error) => Logger.warn(TAG, `save queue failed: ${error.message}`));
    AppStateRepository.set(KEY_INDEX, `${this.currentIndex}`)
      .catch((error: Error) => Logger.warn(TAG, 'save index failed'));
    const current: Track | null = this.currentTrack();
    AppStateRepository.set(KEY_CURRENT_ID, current === null ? '' : current.id)
      .catch((error: Error) => Logger.warn(TAG, 'save current id failed'));
    this.savePosition();
    AppStateRepository.set(KEY_SHUFFLE, `${this.shuffleEnabled}`)
      .catch((error: Error) => Logger.warn(TAG, 'save shuffle failed'));
    AppStateRepository.set(KEY_REPEAT, this.repeatMode)
      .catch((error: Error) => Logger.warn(TAG, 'save repeat failed'));
    AppStateRepository.set(KEY_VOLUME, `${this.volume}`)
      .catch((error: Error) => Logger.warn(TAG, 'save volume failed'));
  }

  private savePosition(): void {
    if (this.context === null) {
      return;
    }
    AppStateRepository.set(KEY_POSITION, `${Math.floor(this.positionMs)}`)
      .catch((error: Error) => Logger.warn(TAG, 'save position failed'));
  }

  private closeFd(): void {
    if (this.openedFd >= 0) {
      try {
        fs.closeSync(this.openedFd);
      } catch (error) {
        Logger.warn(TAG, 'close fd failed');
      }
      this.openedFd = -1;
    }
  }

  private async releasePlayer(): Promise<void> {
    this.loadToken++;
    this.rejectStateWait(new Error('AVPlayer released'));
    if (this.player !== null) {
      try {
        await this.player.reset();
        await this.player.release();
      } catch (error) {
        Logger.warn(TAG, 'release player failed');
      }
      this.player = null;
    }
    this.closeFd();
  }

  /**
   * 等待 AVPlayer 进入指定状态。必须复用 createPlayer 里注册的唯一 stateChange 回调，
   * 不能在这里再次 on/off：多次注册仅最后一次生效，off 会移除全部监听，导致 completed 丢失。
   */
  private waitForState(expected: media.AVPlayerState): Promise<void> {
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return Promise.reject(new Error('AVPlayer is null'));
    }
    if (player.state === expected) {
      return Promise.resolve();
    }
    this.rejectStateWait(new Error('wait for player state cancelled'));
    return new Promise<void>((resolve, reject) => {
      this.stateWaitExpected = expected;
      this.stateWaitResolve = resolve;
      this.stateWaitReject = reject;
      this.stateWaitTimer = setTimeout(() => {
        if (this.stateWaitExpected === expected) {
          this.clearStateWait();
          reject(new Error('wait for player state timeout'));
        }
      }, 4000);
    });
  }

  private notifyStateWait(state: media.AVPlayerState): void {
    if (this.stateWaitExpected === null) {
      return;
    }
    if (state === this.stateWaitExpected) {
      const resolve: (() => void) | null = this.stateWaitResolve;
      this.clearStateWait();
      if (resolve !== null) {
        resolve();
      }
      return;
    }
    if (state === 'error') {
      this.rejectStateWait(new Error('AVPlayer entered error state'));
    }
  }

  private rejectStateWait(error: Error): void {
    const reject: ((err: Error) => void) | null = this.stateWaitReject;
    if (reject === null) {
      this.clearStateWait();
      return;
    }
    this.clearStateWait();
    reject(error);
  }

  private clearStateWait(): void {
    if (this.stateWaitTimer !== -1) {
      clearTimeout(this.stateWaitTimer);
      this.stateWaitTimer = -1;
    }
    this.stateWaitExpected = null;
    this.stateWaitResolve = null;
    this.stateWaitReject = null;
  }

  private static parseInt(text: string, fallback: number): number {
    const value: number = parseInt(text, 10);
    return Number.isNaN(value) ? fallback : value;
  }

  private static parseVolume(text: string): number {
    const value: number = parseFloat(text);
    if (Number.isNaN(value)) {
      return 1;
    }
    return Math.min(1, Math.max(0, value));
  }

  private static parseRepeat(text: string): RepeatMode {
    switch (text) {
      case RepeatMode.ONE:
        return RepeatMode.ONE;
      case RepeatMode.OFF:
        return RepeatMode.OFF;
      default:
        return RepeatMode.ALL;
    }
  }

  private static parseLegacyMode(text: string): RepeatMode {
    switch (text) {
      case 'single':
        return RepeatMode.ONE;
      case 'order':
        return RepeatMode.OFF;
      default:
        return RepeatMode.ALL;
    }
  }
}
