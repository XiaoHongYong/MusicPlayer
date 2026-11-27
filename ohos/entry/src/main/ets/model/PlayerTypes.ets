import { Track } from './Track';

export enum RepeatMode {
  OFF = 'off',
  ALL = 'all',
  ONE = 'one'
}

export enum PlayerStatus {
  IDLE = 'idle',
  LOADING = 'loading',
  PLAYING = 'playing',
  PAUSED = 'paused',
  ERROR = 'error'
}

export class CoverPalette {
  primary: string = '#3A3F52';
  secondary: string = '#1B1E2A';
  accent: string = '#5A7BFF';

  constructor(primary: string, secondary: string, accent: string) {
    this.primary = primary;
    this.secondary = secondary;
    this.accent = accent;
  }

  static defaults(): CoverPalette {
    return new CoverPalette('#3A3F52', '#1B1E2A', '#5A7BFF');
  }
}

/**
 * 播放器对外暴露的只读快照，界面拿到后整体替换状态。
 */
export class PlayerSnapshot {
  track: Track | null = null;
  status: PlayerStatus = PlayerStatus.IDLE;
  position: number = 0;
  duration: number = 0;
  shuffle: boolean = false;
  repeatMode: RepeatMode = RepeatMode.ALL;
  volume: number = 1;
  queueLength: number = 0;
  queueIndex: number = -1;
  favorite: boolean = false;
  rating: number = 0;
  buffering: boolean = false;
}

export type PlayerListener = (snapshot: PlayerSnapshot) => void;
export type LibraryChangeListener = () => void;
