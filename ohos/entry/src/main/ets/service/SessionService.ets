import { avSession } from '@kit.AVSessionKit';
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { Track, trackAlbum, trackArtist, trackTitle } from '../model/Track';
import { RepeatMode, PlayerStatus } from '../model/PlayerTypes';
import { Logger } from '../common/Logger';

const TAG = 'SessionService';

export class SessionCallbacks {
  onPlay: () => void = () => {};
  onPause: () => void = () => {};
  onStop: () => void = () => {};
  onNext: () => void = () => {};
  onPrevious: () => void = () => {};
  onSeek: (positionMs: number) => void = (positionMs: number) => {};
  onLoopMode: (shuffle: boolean, repeatMode: RepeatMode) => void =
    (shuffle: boolean, repeatMode: RepeatMode) => {};
}

/**
 * 系统媒体会话：锁屏、播控中心、蓝牙耳机按键、系统歌词字段与 API23+ 桌面歌词。
 */
export class SessionService {
  private session: avSession.AVSession | null = null;
  private callbacks: SessionCallbacks = new SessionCallbacks();
  private assetId: string = '';
  private title: string = '';
  private artist: string = '';
  private album: string = '';
  private duration: number = 0;
  private artwork: image.PixelMap | null = null;
  private lyric: string = '';
  private singleLyric: string = '';
  private desktopLyricSupported: boolean = false;
  private desktopLyricEnabled: boolean = false;
  private desktopLyricVisible: boolean = false;
  private desktopLyricReady: boolean = false;

  async init(context: common.UIAbilityContext, callbacks: SessionCallbacks): Promise<void> {
    this.callbacks = callbacks;
    try {
      try {
        this.desktopLyricSupported = await avSession.isDesktopLyricSupported();
      } catch (error) {
        this.desktopLyricSupported = false;
      }
      const session: avSession.AVSession = await avSession.createAVSession(context, 'MusicPlayer', 'audio');
      this.session = session;
      session.on('play', () => this.callbacks.onPlay());
      session.on('pause', () => this.callbacks.onPause());
      session.on('stop', () => this.callbacks.onStop());
      session.on('playNext', () => this.callbacks.onNext());
      session.on('playPrevious', () => this.callbacks.onPrevious());
      session.on('seek', (time: number) => this.callbacks.onSeek(time));
      session.on('setLoopMode', (mode: avSession.LoopMode) => {
        SessionService.dispatchLoopMode(this.callbacks, mode);
      });
      await session.activate();

      const info: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: context.abilityInfo.bundleName,
            abilityName: context.abilityInfo.name
          }
        ],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent: WantAgent = await wantAgent.getWantAgent(info);
      await session.setLaunchAbility(agent);
      Logger.info(TAG, `AVSession initialized desktopLyric=${this.desktopLyricSupported}`);
    } catch (error) {
      Logger.error(TAG, `init session failed: ${JSON.stringify(error)}`);
      this.session = null;
    }
  }

  isDesktopLyricSupported(): boolean {
    return this.desktopLyricSupported;
  }

  /**
   * 开启/关闭桌面歌词能力；visible=true 时显示悬浮窗。
   * 前台沉浸歌词页通常传 visible=false，退后台再显示。
   */
  async applyDesktopLyric(enabled: boolean, visible: boolean): Promise<void> {
    this.desktopLyricEnabled = enabled;
    this.desktopLyricVisible = visible;
    if (this.session === null || !this.desktopLyricSupported) {
      return;
    }
    try {
      if (enabled) {
        if (!this.desktopLyricReady) {
          await this.session.enableDesktopLyric(true);
          this.desktopLyricReady = true;
        }
        await this.session.setDesktopLyricVisible(visible);
      } else if (this.desktopLyricReady) {
        await this.session.setDesktopLyricVisible(false);
        await this.session.enableDesktopLyric(false);
        this.desktopLyricReady = false;
      }
    } catch (error) {
      Logger.warn(TAG, `apply desktop lyric failed: ${JSON.stringify(error)}`);
    }
  }

  async setMetadata(track: Track, artwork: image.PixelMap | null, lyric: string): Promise<void> {
    if (this.session === null) {
      return;
    }
    this.assetId = track.id;
    this.title = trackTitle(track);
    this.artist = trackArtist(track);
    this.album = trackAlbum(track);
    this.duration = track.duration;
    this.artwork = artwork;
    this.lyric = lyric;
    await this.pushMetadata();
    // 元数据带上 lyric 后再刷新桌面歌词可见性。
    if (this.desktopLyricEnabled) {
      await this.applyDesktopLyric(true, this.desktopLyricVisible);
    }
  }

  async setFavorite(favorite: boolean): Promise<void> {
    if (this.session === null) {
      return;
    }
    try {
      await this.session.setAVPlaybackState({ isFavorite: favorite });
    } catch (error) {
      Logger.warn(TAG, 'set favorite state failed');
    }
  }

  async setSingleLyric(text: string): Promise<void> {
    if (this.session === null || text === this.singleLyric) {
      return;
    }
    this.singleLyric = text;
    await this.pushMetadata();
  }

  async updateState(status: PlayerStatus, position: number, duration: number,
    shuffle: boolean, repeatMode: RepeatMode, favorite: boolean): Promise<void> {
    if (this.session === null) {
      return;
    }
    const playbackPosition: avSession.PlaybackPosition = {
      elapsedTime: Math.max(0, Math.floor(position)),
      updateTime: Date.now()
    };
    const state: avSession.AVPlaybackState = {
      state: SessionService.toPlaybackState(status),
      position: playbackPosition,
      speed: 1.0,
      loopMode: SessionService.toLoopMode(shuffle, repeatMode),
      isFavorite: favorite,
      duration: Math.max(0, Math.floor(duration))
    };
    try {
      await this.session.setAVPlaybackState(state);
    } catch (error) {
      Logger.warn(TAG, 'update playback state failed');
    }
  }

  async clearLyric(): Promise<void> {
    this.lyric = '';
    this.singleLyric = '';
    await this.pushMetadata();
  }

  async destroy(): Promise<void> {
    if (this.session === null) {
      return;
    }
    try {
      await this.session.destroy();
    } catch (error) {
      Logger.warn(TAG, 'destroy session failed');
    }
    this.session = null;
  }

  private async pushMetadata(): Promise<void> {
    if (this.session === null) {
      return;
    }
    const metadata: avSession.AVMetadata = {
      assetId: this.assetId,
      title: this.title,
      artist: this.artist,
      album: this.album,
      duration: this.duration,
      lyric: this.lyric,
      singleLyricText: this.singleLyric
    };
    if (this.artwork !== null) {
      metadata.mediaImage = this.artwork;
    }
    try {
      await this.session.setAVMetadata(metadata);
    } catch (error) {
      Logger.warn(TAG, 'set metadata failed');
    }
  }

  private static toPlaybackState(status: PlayerStatus): avSession.PlaybackState {
    switch (status) {
      case PlayerStatus.PLAYING:
        return avSession.PlaybackState.PLAYBACK_STATE_PLAY;
      case PlayerStatus.LOADING:
        return avSession.PlaybackState.PLAYBACK_STATE_BUFFERING;
      case PlayerStatus.PAUSED:
        return avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
      case PlayerStatus.ERROR:
        return avSession.PlaybackState.PLAYBACK_STATE_ERROR;
      default:
        return avSession.PlaybackState.PLAYBACK_STATE_IDLE;
    }
  }

  private static toLoopMode(shuffle: boolean, repeatMode: RepeatMode): avSession.LoopMode {
    if (shuffle) {
      return avSession.LoopMode.LOOP_MODE_SHUFFLE;
    }
    switch (repeatMode) {
      case RepeatMode.ONE:
        return avSession.LoopMode.LOOP_MODE_SINGLE;
      case RepeatMode.OFF:
        return avSession.LoopMode.LOOP_MODE_SEQUENCE;
      default:
        return avSession.LoopMode.LOOP_MODE_LIST;
    }
  }

  private static dispatchLoopMode(callbacks: SessionCallbacks, mode: avSession.LoopMode): void {
    switch (mode) {
      case avSession.LoopMode.LOOP_MODE_SINGLE:
        callbacks.onLoopMode(false, RepeatMode.ONE);
        break;
      case avSession.LoopMode.LOOP_MODE_SHUFFLE:
        callbacks.onLoopMode(true, RepeatMode.ALL);
        break;
      case avSession.LoopMode.LOOP_MODE_SEQUENCE:
        callbacks.onLoopMode(false, RepeatMode.OFF);
        break;
      default:
        callbacks.onLoopMode(false, RepeatMode.ALL);
        break;
    }
  }
}
