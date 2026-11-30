import { image } from '@kit.ImageKit';
import { effectKit } from '@kit.ArkGraphics2D';
import { fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { Logger } from '../common/Logger';
import { CoverPalette } from '../model/PlayerTypes';

const TAG = 'CoverService';

class Rgb {
  r: number = 0;
  g: number = 0;
  b: number = 0;
}

function clamp(value: number, minimum: number, maximum: number): number {
  return Math.min(maximum, Math.max(minimum, value));
}

function luminance(color: Rgb): number {
  return (0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b) / 255;
}

function scaleToLuminance(color: Rgb, target: number): string {
  const current: number = luminance(color);
  if (current <= 0.001) {
    return '#14151A';
  }
  const factor: number = target / current;
  const r: number = Math.round(clamp(color.r * factor, 0, 255));
  const g: number = Math.round(clamp(color.g * factor, 0, 255));
  const b: number = Math.round(clamp(color.b * factor, 0, 255));
  return `#${toHex(r)}${toHex(g)}${toHex(b)}`;
}

function toHex(value: number): string {
  const text: string = clamp(Math.round(value), 0, 255).toString(16);
  return text.length === 1 ? `0${text}` : text;
}

function parseHexRgb(hex: string): Rgb | null {
  const raw: string = hex.startsWith('#') ? hex.substring(1) : hex;
  if (raw.length === 6) {
    const rgb = new Rgb();
    rgb.r = Number.parseInt(raw.substring(0, 2), 16);
    rgb.g = Number.parseInt(raw.substring(2, 4), 16);
    rgb.b = Number.parseInt(raw.substring(4, 6), 16);
    if (Number.isNaN(rgb.r) || Number.isNaN(rgb.g) || Number.isNaN(rgb.b)) {
      return null;
    }
    return rgb;
  }
  if (raw.length === 8) {
    const rgb = new Rgb();
    rgb.r = Number.parseInt(raw.substring(2, 4), 16);
    rgb.g = Number.parseInt(raw.substring(4, 6), 16);
    rgb.b = Number.parseInt(raw.substring(6, 8), 16);
    if (Number.isNaN(rgb.r) || Number.isNaN(rgb.g) || Number.isNaN(rgb.b)) {
      return null;
    }
    return rgb;
  }
  return null;
}

function toRgb(color: effectKit.Color): Rgb {
  const rgb = new Rgb();
  rgb.r = color.red;
  rgb.g = color.green;
  rgb.b = color.blue;
  return rgb;
}

export class CoverService {
  private static paletteCache: Map<string, CoverPalette> = new Map<string, CoverPalette>();
  private static readonly CACHE_LIMIT: number = 120;
  /** 主色亮度策略变更时递增，避免沿用过暗的旧缓存。 */
  private static readonly PALETTE_VERSION: number = 3;

  /** 按比例压暗 `#RRGGBB` / `#AARRGGBB`，amount 0–1。 */
  static darken(hex: string, amount: number): string {
    const rgb: Rgb | null = parseHexRgb(hex);
    if (rgb === null) {
      return hex;
    }
    const factor: number = 1 - clamp(amount, 0, 1);
    return `#${toHex(rgb.r * factor)}${toHex(rgb.g * factor)}${toHex(rgb.b * factor)}`;
  }

  /** 给 `#RRGGBB` 加上 ArkUI 的 `#AARRGGBB` 透明度。 */
  static withAlpha(hex: string, alpha: number): string {
    const rgb: Rgb | null = parseHexRgb(hex);
    if (rgb === null) {
      return hex;
    }
    const aa: string = toHex(clamp(alpha, 0, 1) * 255);
    return `#${aa}${toHex(rgb.r)}${toHex(rgb.g)}${toHex(rgb.b)}`;
  }

  /**
   * 从封面提取主色并转换成适合做背景的深浅两个颜色。
   */
  static async palette(coverPath: string): Promise<CoverPalette> {
    if (coverPath.length === 0) {
      return CoverPalette.defaults();
    }
    const cacheKey: string = `${CoverService.PALETTE_VERSION}:${coverPath}`;
    const cached: CoverPalette | undefined = CoverService.paletteCache.get(cacheKey);
    if (cached !== undefined) {
      return cached;
    }
    let pixelMap: image.PixelMap | null = null;
    let source: image.ImageSource | null = null;
    try {
      source = image.createImageSource(coverPath);
      pixelMap = await source.createPixelMap({ desiredSize: { width: 48, height: 48 } });
      const colorPicker: effectKit.ColorPicker = await effectKit.createColorPicker(pixelMap);
      const main: Rgb = toRgb(colorPicker.getMainColorSync());
      const average: Rgb = toRgb(colorPicker.getAverageColor());
      const vivid: Rgb = toRgb(colorPicker.getHighestSaturationColor());
      // primary = 封面下氛围光（中亮）；secondary = 底部收束，仍带色相。
      const palette = new CoverPalette(
        scaleToLuminance(main, 0.40),
        scaleToLuminance(average, 0.16),
        scaleToLuminance(vivid, 0.62)
      );
      if (CoverService.paletteCache.size >= CoverService.CACHE_LIMIT) {
        CoverService.paletteCache.clear();
      }
      CoverService.paletteCache.set(cacheKey, palette);
      return palette;
    } catch (error) {
      Logger.warn(TAG, `extract palette failed: ${JSON.stringify(error)}`);
      return CoverPalette.defaults();
    } finally {
      if (pixelMap !== null) {
        await pixelMap.release();
      }
      if (source !== null) {
        await source.release();
      }
    }
  }

  static async loadPixelMap(coverPath: string, size: number): Promise<image.PixelMap | null> {
    if (coverPath.length === 0) {
      return null;
    }
    let source: image.ImageSource | null = null;
    try {
      source = image.createImageSource(coverPath);
      return await source.createPixelMap({ desiredSize: { width: size, height: size } });
    } catch (error) {
      Logger.warn(TAG, `load cover failed: ${JSON.stringify(error)}`);
      return null;
    } finally {
      if (source !== null) {
        await source.release();
      }
    }
  }

  /**
   * 从已下载/导入的音频文件抽取内嵌封面并保存。
   * 成功返回 destination，失败返回空串。
   */
  static async extractFromAudio(audioPath: string, destination: string): Promise<string> {
    if (audioPath.length === 0 || destination.length === 0) {
      return '';
    }
    let file: fs.File | null = null;
    let extractor: media.AVMetadataExtractor | null = null;
    let cover: image.PixelMap | null = null;
    try {
      if (!fs.accessSync(audioPath)) {
        return '';
      }
      const stat = fs.statSync(audioPath);
      file = fs.openSync(audioPath, fs.OpenMode.READ_ONLY);
      extractor = await media.createAVMetadataExtractor();
      extractor.fdSrc = { fd: file.fd, offset: 0, length: stat.size };
      try {
        cover = await extractor.fetchAlbumCover();
      } catch (_e) {
        cover = null;
      }
      if (cover === null) {
        return '';
      }
      const ok = await CoverService.saveCover(cover, destination);
      return ok ? destination : '';
    } catch (error) {
      Logger.warn(TAG, `extractFromAudio failed: ${JSON.stringify(error)}`);
      return '';
    } finally {
      if (cover !== null) {
        await cover.release();
      }
      if (extractor !== null) {
        await extractor.release();
      }
      if (file !== null) {
        fs.closeSync(file);
      }
    }
  }

  /**
   * 把导入时提取到的封面写进应用沙箱。
   */
  static async saveCover(pixelMap: image.PixelMap, destination: string): Promise<boolean> {
    let file: fs.File | null = null;
    const packer: image.ImagePacker = image.createImagePacker();
    try {
      file = fs.openSync(destination, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      const options: image.PackingOption = { format: 'image/jpeg', quality: 88 };
      await packer.packToFile(pixelMap, file.fd, options);
      return true;
    } catch (error) {
      Logger.warn(TAG, `save cover failed: ${JSON.stringify(error)}`);
      return false;
    } finally {
      if (file !== null) {
        fs.closeSync(file);
      }
      await packer.release();
    }
  }

  static clear(): void {
    CoverService.paletteCache.clear();
  }
}
