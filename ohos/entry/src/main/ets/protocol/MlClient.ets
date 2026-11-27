import { http } from '@kit.NetworkKit';
import { Format } from '../common/Format';
import { Logger } from '../common/Logger';
import { ByteUtil } from './ByteUtil';
import { MbXmlNode, MbXmlParser, MbXmlWriter } from './MbXml';
import { MlPacket } from './MlPacket';
import { MlLyricsInfo, MlSearchResult } from './MlTypes';

const TAG = 'MlClient';
const SEARCH_HOST = 'search.crintsoft.com';
const SEARCH_PATH = '/searchlyrics.htm';
const CLIENT_NAME = 'MusicPlayer 1.0.0';
const PORT_BEGIN = 8000;
const PORT_END = 8050;

/**
 * MiniLyrics 在线歌词客户端：searchV1 + HTTP 下载。
 * 协议细节对齐桌面端 MLProtocol / CMLClientSession。
 */
export class MlClient {
  private static searchPort: number = 80;
  private static downloadPort: number = 80;

  static async search(artist: string, title: string, onlyMatched: boolean = false,
    requestPage: number = 0): Promise<MlSearchResult> {
    if (artist.trim().length === 0 && title.trim().length === 0) {
      throw new Error('歌手和标题不能同时为空');
    }

    const writer = new MbXmlWriter();
    writer.writeStartElement('searchV1');
    writer.writeAttribute('client', CLIENT_NAME);
    if (artist.length > 0) {
      writer.writeAttribute('artist', artist);
    }
    if (title.length > 0) {
      writer.writeAttribute('title', title);
    }
    if (requestPage !== 0) {
      writer.writeAttribute('RequestPage', `${requestPage}`);
    }
    if (onlyMatched) {
      writer.writeAttribute('OnlyMatched', '1');
    }
    writer.writeEndElement();

    const payload: Uint8Array = writer.getBuffer();
    const packet: Uint8Array = MlPacket.wrap(payload);
    const responseBody: Uint8Array = await MlClient.postSearch(packet);
    const plain: Uint8Array = MlPacket.unwrap(responseBody);
    const root: MbXmlNode = MbXmlParser.parse(plain);
    return MlClient.parseSearchReturn(root);
  }

  static async download(url: string): Promise<Uint8Array> {
    const ports: number[] = MlClient.downloadPortsFor(url);
    let lastError: Error = new Error('下载失败');
    for (let i = 0; i < ports.length; i++) {
      const requestUrl: string = MlClient.urlWithPort(url, ports[i]);
      try {
        const body: Uint8Array = await MlClient.httpGetBytes(requestUrl);
        if (body.length > 0) {
          MlClient.downloadPort = ports[i];
          return body;
        }
        lastError = new Error('下载内容为空');
      } catch (error) {
        lastError = new Error(`${error}`);
        Logger.warn(TAG, `download port ${ports[i]} failed: ${lastError.message}`);
      }
    }
    throw lastError;
  }

  private static parseSearchReturn(root: MbXmlNode): MlSearchResult {
    if (root.name !== 'return') {
      throw new Error('返回根节点不是 return');
    }
    const result = new MlSearchResult();
    result.resultCode = root.getProperty('result');
    result.message = root.getProperty('msg');
    if (result.message.length === 0) {
      result.message = root.getProperty('message');
    }
    result.serverUrl = root.getProperty('server_url');
    result.pageCount = root.getPropertyInt('PageCount', 1);
    result.curPage = root.getPropertyInt('CurPage', 0);
    result.ok = result.resultCode === 'OK';

    const orgCmd: string = root.getProperty('orgcmd');
    if (orgCmd.length > 0 && orgCmd !== 'searchV1') {
      throw new Error(`命令不匹配: ${orgCmd}`);
    }

    if (!result.ok && result.resultCode !== 'NOT_FOUND') {
      throw new Error(result.message.length > 0 ? result.message : `搜索失败: ${result.resultCode}`);
    }

    for (let i = 0; i < root.children.length; i++) {
      const child: MbXmlNode = root.children[i];
      if (child.name !== 'fileinfo') {
        continue;
      }
      const info = new MlLyricsInfo();
      info.artist = child.getProperty('artist');
      info.title = child.getProperty('title');
      info.album = child.getProperty('album');
      info.uploader = child.getProperty('uploader');
      info.link = result.serverUrl + child.getProperty('link');
      info.timeLength = child.getPropertyInt('timelength', 0);
      info.rate = child.getPropertyFloat('rate', 0);
      info.rateCount = child.getPropertyInt('ratecount', 0);
      info.downloads = child.getPropertyInt('downloads', 0);
      result.files.push(info);
    }
    return result;
  }

  private static async postSearch(body: Uint8Array): Promise<Uint8Array> {
    const ports: number[] = MlClient.searchPorts();
    let lastError: Error = new Error('无法连接歌词服务器');
    for (let i = 0; i < ports.length; i++) {
      const port: number = ports[i];
      try {
        const response: Uint8Array = await MlClient.httpPost(port, body);
        MlClient.searchPort = port;
        return response;
      } catch (error) {
        lastError = new Error(`${error}`);
        Logger.warn(TAG, `search port ${port} failed: ${lastError.message}`);
      }
    }
    throw lastError;
  }

  private static searchPorts(): number[] {
    const ports: number[] = [];
    const pushUnique = (port: number): void => {
      if (ports.indexOf(port) < 0) {
        ports.push(port);
      }
    };
    pushUnique(MlClient.searchPort);
    pushUnique(80);
    for (let p = PORT_BEGIN; p <= PORT_END; p++) {
      pushUnique(p);
    }
    return ports;
  }

  private static downloadPortsFor(url: string): number[] {
    const parsed = MlClient.parseUrl(url);
    const ports: number[] = [];
    const pushUnique = (port: number): void => {
      if (ports.indexOf(port) < 0) {
        ports.push(port);
      }
    };
    if (parsed.port > 0 && parsed.port !== 80) {
      pushUnique(parsed.port);
      return ports;
    }
    // 主机端口为 80 时按桌面端逻辑轮换下载端口。
    pushUnique(MlClient.downloadPort);
    pushUnique(80);
    for (let p = PORT_BEGIN; p <= PORT_END; p++) {
      pushUnique(p);
    }
    return ports;
  }

  private static async httpPost(port: number, body: Uint8Array): Promise<Uint8Array> {
    const url: string = port === 80 ?
      `http://${SEARCH_HOST}${SEARCH_PATH}` :
      `http://${SEARCH_HOST}:${port}${SEARCH_PATH}`;
    const client: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.POST,
        header: {
          'User-Agent': 'MusicPlayer',
          'Connection': 'close',
          'Content-Type': 'application/octet-stream'
        },
        extraData: MlClient.toArrayBuffer(body),
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 20000
      });
      if (response.responseCode !== 200) {
        throw new Error(`HTTP ${response.responseCode}`);
      }
      return MlClient.asBytes(response.result);
    } finally {
      client.destroy();
    }
  }

  private static async httpGetBytes(url: string): Promise<Uint8Array> {
    const client: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': CLIENT_NAME,
          'Connection': 'close'
        },
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 30000
      });
      if (response.responseCode !== 200) {
        throw new Error(`HTTP ${response.responseCode}`);
      }
      return MlClient.asBytes(response.result);
    } finally {
      client.destroy();
    }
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

  private static toArrayBuffer(body: Uint8Array): ArrayBuffer {
    const copy: ArrayBuffer = new ArrayBuffer(body.length);
    new Uint8Array(copy).set(body);
    return copy;
  }

  private static parseUrl(url: string): UrlParts {
    const parts = new UrlParts();
    let rest: string = url;
    if (rest.indexOf('http://') === 0) {
      rest = rest.substring(7);
    } else if (rest.indexOf('https://') === 0) {
      rest = rest.substring(8);
      parts.port = 443;
    }
    const slash: number = rest.indexOf('/');
    const hostPort: string = slash >= 0 ? rest.substring(0, slash) : rest;
    parts.path = slash >= 0 ? rest.substring(slash) : '/';
    const colon: number = hostPort.indexOf(':');
    if (colon >= 0) {
      parts.host = hostPort.substring(0, colon);
      const parsedPort: number = parseInt(hostPort.substring(colon + 1), 10);
      parts.port = Number.isNaN(parsedPort) ? 80 : parsedPort;
    } else {
      parts.host = hostPort;
    }
    return parts;
  }

  private static urlWithPort(url: string, port: number): string {
    const parsed: UrlParts = MlClient.parseUrl(url);
    if (port === 80) {
      return `http://${parsed.host}${parsed.path}`;
    }
    return `http://${parsed.host}:${port}${parsed.path}`;
  }
}

class UrlParts {
  host: string = '';
  port: number = 80;
  path: string = '/';
}
