import { ByteUtil } from './ByteUtil';

const BX_ID_BINDATA: number = 1;
const BX_ID_L_BRACKET: number = 2;
const BX_ID_R_BRACKET: number = 3;
const BX_ID_ELEMENT_END: number = 4;
const BX_ID_STR_START: number = 10;

const BXF_BYTE_INDEX: number = 1 << 1;
const BXF_WORD_INDEX: number = 1 << 2;
const BXF_DWORD_INDEX: number = 1 << 3;

export class MbXmlNode {
  name: string = '';
  content: string = '';
  properties: Map<string, string> = new Map<string, string>();
  children: MbXmlNode[] = [];

  getProperty(name: string): string {
    const value: string | undefined = this.properties.get(name);
    return value === undefined ? '' : value;
  }

  getPropertyInt(name: string, defaultValue: number = 0): number {
    const text: string = this.getProperty(name);
    if (text.length === 0) {
      return defaultValue;
    }
    const value: number = Number.parseInt(text, 10);
    return Number.isNaN(value) ? defaultValue : value;
  }

  getPropertyFloat(name: string, defaultValue: number = 0): number {
    const text: string = this.getProperty(name);
    if (text.length === 0) {
      return defaultValue;
    }
    const value: number = Number.parseFloat(text);
    return Number.isNaN(value) ? defaultValue : value;
  }
}

/**
 * MiniLyrics Binary XML（MBXML 1.0）读写，对齐 Utils/MLBinXMLParser。
 */
export class MbXmlWriter {
  private strTable: Map<string, number> = new Map<string, number>();
  private content: number[] = [];
  private elementDeep: number = 0;
  private inElementHead: boolean = false;

  writeStartElement(name: string): void {
    if (this.inElementHead) {
      this.content.push(BX_ID_R_BRACKET);
    }
    this.inElementHead = true;
    this.content.push(BX_ID_L_BRACKET);
    this.content.push(this.getStrIndex(name));
    this.elementDeep++;
  }

  writeAttribute(name: string, value: string): void {
    this.content.push(this.getStrIndex(name));
    this.content.push(this.getStrIndex(value));
  }

  writeEndElement(): void {
    this.elementDeep--;
    this.content.push(BX_ID_ELEMENT_END);
    this.inElementHead = false;
  }

  getBuffer(): Uint8Array {
    const parts: Uint8Array[] = [];
    parts.push(ByteUtil.encodeUtf8('MBXML'));
    parts.push(Uint8Array.from([0x31]));
    parts.push(ByteUtil.u32ToLe(BXF_BYTE_INDEX));
    parts.push(ByteUtil.u32ToLe(0)); // total length placeholder

    // ST：length 含块头（与 C++ writeStrTable 一致）
    const ordered: string[] = new Array<string>(this.strTable.size);
    this.strTable.forEach((index: number, text: string) => {
      ordered[index - BX_ID_STR_START] = text;
    });
    const stDataParts: Uint8Array[] = [ByteUtil.u32ToLe(ordered.length)];
    for (let i = 0; i < ordered.length; i++) {
      stDataParts.push(ByteUtil.encodeUtf8(ordered[i]));
      stDataParts.push(Uint8Array.from([0]));
    }
    const stData: Uint8Array = ByteUtil.concat(stDataParts);
    const stLen: number = 2 + 4 + stData.length;
    parts.push(ByteUtil.encodeUtf8('ST'));
    parts.push(ByteUtil.u32ToLe(stLen));
    parts.push(stData);

    // CT：length 仅为内容字节数（与 C++ writeContentBlock 一致）
    const ctData: Uint8Array = new Uint8Array(this.content.length);
    for (let i = 0; i < this.content.length; i++) {
      ctData[i] = this.content[i] & 0xFF;
    }
    parts.push(ByteUtil.encodeUtf8('CT'));
    parts.push(ByteUtil.u32ToLe(ctData.length));
    parts.push(ctData);

    const buffer: Uint8Array = ByteUtil.concat(parts);
    const totalLe: Uint8Array = ByteUtil.u32ToLe(buffer.length);
    buffer[10] = totalLe[0];
    buffer[11] = totalLe[1];
    buffer[12] = totalLe[2];
    buffer[13] = totalLe[3];
    return buffer;
  }

  private getStrIndex(text: string): number {
    const existing: number | undefined = this.strTable.get(text);
    if (existing !== undefined) {
      return existing;
    }
    const index: number = this.strTable.size + BX_ID_STR_START;
    this.strTable.set(text, index);
    return index;
  }
}

export class MbXmlParser {
  static parse(data: Uint8Array): MbXmlNode {
    if (!ByteUtil.startsWithAscii(data, 'MBXML')) {
      throw new Error('无效的 MBXML 头');
    }
    let offset: number = 5;
    if (data[offset] !== 0x31) {
      throw new Error('不支持的 MBXML 版本');
    }
    offset++;
    const flags: number = ByteUtil.u32FromLe(data, offset);
    offset += 4;
    const totalLength: number = ByteUtil.u32FromLe(data, offset);
    offset += 4;
    const end: number = Math.min(totalLength, data.length);

    let indexSize: number = 4;
    if ((flags & BXF_BYTE_INDEX) !== 0) {
      indexSize = 1;
    } else if ((flags & BXF_WORD_INDEX) !== 0) {
      indexSize = 2;
    } else if ((flags & BXF_DWORD_INDEX) !== 0) {
      indexSize = 4;
    } else {
      throw new Error('MBXML 缺少索引宽度标记');
    }

    const strTable: string[] = [];
    const binTable: Uint8Array[] = [];
    let content: Uint8Array | null = null;

    while (offset + 6 <= end) {
      const blockName: string = ByteUtil.decodeUtf8(data.subarray(offset, offset + 2));
      offset += 2;
      const rawLen: number = ByteUtil.u32FromLe(data, offset);
      offset += 4;

      if (blockName === 'ST' || blockName === 'BN') {
        const dataLen: number = rawLen - 6;
        if (dataLen < 0 || offset + dataLen > end) {
          throw new Error(`MBXML ${blockName} 块长度无效`);
        }
        if (blockName === 'ST') {
          const count: number = ByteUtil.u32FromLe(data, offset);
          let pos: number = offset + 4;
          const limit: number = offset + dataLen;
          for (let i = 0; i < count && pos < limit; i++) {
            let endPos: number = pos;
            while (endPos < limit && data[endPos] !== 0) {
              endPos++;
            }
            strTable.push(ByteUtil.decodeUtf8(data.subarray(pos, endPos)));
            pos = endPos + 1;
          }
        } else {
          const count: number = ByteUtil.u32FromLe(data, offset);
          let pos: number = offset + 4;
          for (let i = 0; i < count; i++) {
            const itemLen: number = ByteUtil.u32FromLe(data, pos);
            pos += 4;
            binTable.push(data.subarray(pos, pos + itemLen));
            pos += itemLen;
          }
        }
        offset += dataLen;
      } else if (blockName === 'CT') {
        // CT 的 length 字段是内容字节数，不含块头（服务端与客户端写端一致）。
        if (offset + rawLen > end) {
          throw new Error('MBXML CT 块长度无效');
        }
        content = data.subarray(offset, offset + rawLen);
        offset += rawLen;
        break;
      } else {
        throw new Error(`未知 MBXML 块: ${blockName}`);
      }
    }

    if (content === null) {
      throw new Error('MBXML 缺少内容块');
    }
    return MbXmlParser.parseContent(content, indexSize, strTable, binTable);
  }

  private static parseContent(content: Uint8Array, indexSize: number, strTable: string[],
    binTable: Uint8Array[]): MbXmlNode {
    const state = new ParseState(content, indexSize, strTable, binTable);
    return state.parseEntity();
  }
}

class ParseState {
  private readonly data: Uint8Array;
  private readonly indexSize: number;
  private readonly strTable: string[];
  private readonly binTable: Uint8Array[];
  private pos: number = 0;

  constructor(data: Uint8Array, indexSize: number, strTable: string[], binTable: Uint8Array[]) {
    this.data = data;
    this.indexSize = indexSize;
    this.strTable = strTable;
    this.binTable = binTable;
  }

  parseEntity(): MbXmlNode {
    if (this.readIndex() !== BX_ID_L_BRACKET) {
      throw new Error('MBXML 期望元素起始');
    }
    const node = new MbXmlNode();
    node.name = this.getStr(this.readIndex());

    while (this.pos < this.data.length) {
      const mark: number = this.peekIndex();
      if (mark === BX_ID_R_BRACKET || mark === BX_ID_ELEMENT_END) {
        break;
      }
      const propName: string = this.getStr(this.readIndex());
      const valueId: number = this.readIndex();
      if (valueId === BX_ID_BINDATA) {
        const binIndex: number = this.readIndex();
        node.properties.set(propName, this.getBinText(binIndex));
      } else {
        node.properties.set(propName, this.getStr(valueId));
      }
    }

    if (this.pos < this.data.length && this.peekIndex() === BX_ID_R_BRACKET) {
      this.readIndex();
      if (this.pos < this.data.length) {
        const next: number = this.peekIndex();
        if (next !== BX_ID_L_BRACKET && next !== BX_ID_ELEMENT_END) {
          if (next === BX_ID_BINDATA) {
            this.readIndex();
            node.content = this.getBinText(this.readIndex());
          } else {
            node.content = this.getStr(this.readIndex());
          }
        }
      }
    }

    while (this.pos < this.data.length && this.peekIndex() === BX_ID_L_BRACKET) {
      node.children.push(this.parseEntity());
    }

    if (this.pos >= this.data.length || this.readIndex() !== BX_ID_ELEMENT_END) {
      throw new Error('MBXML 期望元素结束');
    }
    return node;
  }

  private peekIndex(): number {
    if (this.pos + this.indexSize > this.data.length) {
      throw new Error('MBXML 内容越界');
    }
    if (this.indexSize === 1) {
      return this.data[this.pos];
    }
    if (this.indexSize === 2) {
      return ByteUtil.u16FromLe(this.data, this.pos);
    }
    return ByteUtil.u32FromLe(this.data, this.pos);
  }

  private readIndex(): number {
    const value: number = this.peekIndex();
    this.pos += this.indexSize;
    return value;
  }

  private getStr(index: number): string {
    const i: number = index - BX_ID_STR_START;
    if (i < 0 || i >= this.strTable.length) {
      return '';
    }
    return this.strTable[i];
  }

  private getBinText(index: number): string {
    if (index < 0 || index >= this.binTable.length) {
      return '';
    }
    return ByteUtil.decodeUtf8(this.binTable[index]);
  }
}
