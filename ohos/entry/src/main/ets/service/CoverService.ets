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

  /**
   * 从封面提取主色并转换成适合做背景的深浅两个颜色。
   */
  static async palette(coverPath: string): Promise<CoverPalette> {
    if (coverPath.length === 0) {
      return CoverPalette.defaults();
    }
    const cached: CoverPalette | undefined = CoverService.paletteCache.get(coverPath);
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
      const palette = new CoverPalette(
        scaleToLuminance(main, 0.34),
        scaleToLuminance(average, 0.07),
        scaleToLuminance(vivid, 0.58)
      );
      if (CoverService.paletteCache.size >= CoverService.CACHE_LIMIT) {
        CoverService.paletteCache.clear();
      }
      CoverService.paletteCache.set(coverPath, palette);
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
