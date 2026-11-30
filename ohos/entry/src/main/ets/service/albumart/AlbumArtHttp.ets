import { http } from '@kit.NetworkKit';
import { ByteUtil } from '../../protocol/ByteUtil';
import { Logger } from '../../common/Logger';

const TAG = 'AlbumArtHttp';
const MIN_INTERVAL_MS: number = 1100;

/**
 * 封面搜索专用 HTTPS GET：限速、自定义 UA / Referer。
 */
export class AlbumArtHttp {
  private static lastRequestMs: number = 0;

  static async getBytes(url: string, userAgent: string, referer: string = ''): Promise<Uint8Array> {
    await AlbumArtHttp.waitRateLimit();
    const client: http.HttpRequest = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': userAgent,
        'Connection': 'close',
        'Accept': '*/*'
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 20000
      });
      if (response.responseCode !== 200) {
        throw new Error(`HTTP ${response.responseCode} (${url})`);
      }
      return AlbumArtHttp.asBytes(response.result);
    } catch (error) {
      const message: string = `${error}`;
      Logger.warn(TAG, `GET failed: ${url} ${message}`);
      throw new Error(message);
    } finally {
      client.destroy();
    }
  }

  static async getText(url: string, userAgent: string, referer: string = ''): Promise<string> {
    const bytes: Uint8Array = await AlbumArtHttp.getBytes(url, userAgent, referer);
    return ByteUtil.decodeUtf8(bytes);
  }

  static guessImageExt(data: Uint8Array): string {
    if (data.length >= 8 &&
      data[0] === 0x89 && data[1] === 0x50 && data[2] === 0x4E && data[3] === 0x47) {
      return '.png';
    }
    if (data.length >= 3 && data[0] === 0xFF && data[1] === 0xD8 && data[2] === 0xFF) {
      return '.jpg';
    }
    if (data.length >= 6 &&
      data[0] === 0x47 && data[1] === 0x49 && data[2] === 0x46) {
      return '.gif';
    }
    if (data.length >= 2 && data[0] === 0x42 && data[1] === 0x4D) {
      return '.bmp';
    }
    return '.err';
  }

  private static async waitRateLimit(): Promise<void> {
    const now: number = Date.now();
    const elapsed: number = now - AlbumArtHttp.lastRequestMs;
    if (AlbumArtHttp.lastRequestMs > 0 && elapsed < MIN_INTERVAL_MS) {
      await AlbumArtHttp.sleep(MIN_INTERVAL_MS - elapsed);
    }
    AlbumArtHttp.lastRequestMs = Date.now();
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), ms);
    });
  }

  private static asBytes(result: string | Object | ArrayBuffer): Uint8Array {
    if (result instanceof ArrayBuffer) {
      return new Uint8Array(result);
    }
    if (typeof result === 'string') {
      return ByteUtil.encodeUtf8(result);
    }
    throw new Error('无法解析网络响应');
  }
}
