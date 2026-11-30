import { AppStateRepository } from '../db/AppStateRepository';

import { DEFAULT_ACCENT, Theme } from './Theme';

const KEY_LYRIC_FONT_SIZE = 'settings.lyric_font_size';
const KEY_LYRIC_STACK = 'settings.lyric_bilingual_stack';
const KEY_LYRIC_BILINGUAL = 'settings.lyric_bilingual_mode';
const KEY_LYRIC_FOCUS_SIZE = 'settings.lyric_focus_size';
const KEY_DESKTOP_LYRIC = 'settings.desktop_lyric';
const KEY_ACCENT = 'settings.accent_color';
const KEY_NP_ACTION_MODE = 'settings.now_playing_action_mode';
const KEY_ALBUM_ART_AUTO = 'settings.album_art_auto_download';
const KEY_ALBUM_ART_SOURCE = 'settings.album_art_source';

/** 双语歌词布局：上下 / 并排 / 仅原文。 */
export type LyricBilingualMode = 'stack' | 'side' | 'original';

/** 当前行字号：全部相同 / 放大当前行。 */
export type LyricFocusSizeMode = 'uniform' | 'enlarge';

/** 正在播放页右侧操作：收藏 / 星级评分。 */
export type NowPlayingActionMode = 'like' | 'rating';

/** 在线封面来源：自动 / 仅 MusicBrainz / 仅国内。 */
export type AlbumArtSourceMode = 'auto' | 'musicbrainz' | 'china';

/**
 * 应用偏好（存 app_state）。设置页读写，播放侧读取。
 * 同步策略固定为：元数据 + 全部待下载音频一并拉取，不做按曲勾选。
 */
export class AppSettings {
  static async lyricFontSize(): Promise<number> {
    const text = await AppStateRepository.get(KEY_LYRIC_FONT_SIZE);
    const n = Number.parseInt(text, 10);
    if (n >= 16 && n <= 28) {
      return n;
    }
    return 22;
  }

  static async setLyricFontSize(size: number): Promise<void> {
    const clamped = Math.max(16, Math.min(28, Math.round(size)));
    await AppStateRepository.set(KEY_LYRIC_FONT_SIZE, `${clamped}`);
  }

  /** @deprecated 改用 lyricBilingualMode；保留兼容旧开关。 */
  static async lyricBilingualStack(): Promise<boolean> {
    const mode = await AppSettings.lyricBilingualMode();
    return mode === 'stack' || mode === 'side';
  }

  static async setLyricBilingualStack(on: boolean): Promise<void> {
    await AppSettings.setLyricBilingualMode(on ? 'stack' : 'original');
  }

  static async lyricBilingualMode(): Promise<LyricBilingualMode> {
    const mode = await AppStateRepository.get(KEY_LYRIC_BILINGUAL);
    if (mode === 'stack' || mode === 'side' || mode === 'original') {
      return mode;
    }
    // 兼容旧 key：0=仅原文，其余=上下。
    const legacy = await AppStateRepository.get(KEY_LYRIC_STACK);
    return legacy === '0' ? 'original' : 'stack';
  }

  static async setLyricBilingualMode(mode: LyricBilingualMode): Promise<void> {
    await AppStateRepository.set(KEY_LYRIC_BILINGUAL, mode);
    await AppStateRepository.set(KEY_LYRIC_STACK, mode === 'original' ? '0' : '1');
  }

  /** 当前行是否放大字号。默认放大。 */
  static async lyricFocusSizeMode(): Promise<LyricFocusSizeMode> {
    const mode = await AppStateRepository.get(KEY_LYRIC_FOCUS_SIZE);
    return mode === 'uniform' ? 'uniform' : 'enlarge';
  }

  static async setLyricFocusSizeMode(mode: LyricFocusSizeMode): Promise<void> {
    await AppStateRepository.set(KEY_LYRIC_FOCUS_SIZE, mode);
  }

  static async accentColor(): Promise<string> {
    const text = await AppStateRepository.get(KEY_ACCENT);
    return Theme.normalize(text.length > 0 ? text : DEFAULT_ACCENT);
  }

  static async setAccentColor(color: string): Promise<void> {
    const normalized = Theme.normalize(color);
    await AppStateRepository.set(KEY_ACCENT, normalized);
    Theme.applyAccent(normalized);
  }

  /** 系统桌面歌词（API 23+；不支持时设置项隐藏）。默认关。 */
  static async desktopLyricEnabled(): Promise<boolean> {
    const text = await AppStateRepository.get(KEY_DESKTOP_LYRIC);
    return text === '1';
  }

  static async setDesktopLyricEnabled(on: boolean): Promise<void> {
    await AppStateRepository.set(KEY_DESKTOP_LYRIC, on ? '1' : '0');
  }

  /** 正在播放页右侧：收藏或星级。默认收藏。 */
  static async nowPlayingActionMode(): Promise<NowPlayingActionMode> {
    const text = await AppStateRepository.get(KEY_NP_ACTION_MODE);
    return text === 'rating' ? 'rating' : 'like';
  }

  static async setNowPlayingActionMode(mode: NowPlayingActionMode): Promise<void> {
    await AppStateRepository.set(KEY_NP_ACTION_MODE, mode);
  }

  /** 无封面时自动在线搜索下载。默认开。 */
  static async albumArtAutoDownload(): Promise<boolean> {
    const text = await AppStateRepository.get(KEY_ALBUM_ART_AUTO);
    return text !== '0';
  }

  static async setAlbumArtAutoDownload(on: boolean): Promise<void> {
    await AppStateRepository.set(KEY_ALBUM_ART_AUTO, on ? '1' : '0');
  }

  /** 封面来源：自动 / 仅 MusicBrainz / 仅国内。默认自动。 */
  static async albumArtSource(): Promise<AlbumArtSourceMode> {
    const text = await AppStateRepository.get(KEY_ALBUM_ART_SOURCE);
    if (text === 'musicbrainz' || text === 'china' || text === 'auto') {
      return text;
    }
    return 'auto';
  }

  static async setAlbumArtSource(mode: AlbumArtSourceMode): Promise<void> {
    await AppStateRepository.set(KEY_ALBUM_ART_SOURCE, mode);
  }
}
