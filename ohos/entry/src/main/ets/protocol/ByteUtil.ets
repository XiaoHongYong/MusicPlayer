import { util } from '@kit.ArkTS';

/**
 * 小端整数与 UTF-8 编解码辅助。
 */
export class ByteUtil {
  static concat(parts: Uint8Array[]): Uint8Array {
    let total: number = 0;
    for (let i = 0; i < parts.length; i++) {
      total += parts[i].length;
    }
    const out: Uint8Array = new Uint8Array(total);
    let offset: number = 0;
    for (let i = 0; i < parts.length; i++) {
      out.set(parts[i], offset);
      offset += parts[i].length;
    }
    return out;
  }

  static u32ToLe(value: number): Uint8Array {
    const out: Uint8Array = new Uint8Array(4);
    out[0] = value & 0xFF;
    out[1] = (value >>> 8) & 0xFF;
    out[2] = (value >>> 16) & 0xFF;
    out[3] = (value >>> 24) & 0xFF;
    return out;
  }

  static u32FromLe(data: Uint8Array, offset: number): number {
    return (data[offset] | (data[offset + 1] << 8) | (data[offset + 2] << 16) | (data[offset + 3] << 24)) >>> 0;
  }

  static u16FromLe(data: Uint8Array, offset: number): number {
    return (data[offset] | (data[offset + 1] << 8)) & 0xFFFF;
  }

  static encodeUtf8(text: string): Uint8Array {
    return new util.TextEncoder().encodeInto(text);
  }

  static decodeUtf8(data: Uint8Array): string {
    return new util.TextDecoder('utf-8').decodeToString(data);
  }

  static equal(a: Uint8Array, b: Uint8Array): boolean {
    if (a.length !== b.length) {
      return false;
    }
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) {
        return false;
      }
    }
    return true;
  }

  static startsWithAscii(data: Uint8Array, text: string): boolean {
    if (data.length < text.length) {
      return false;
    }
    for (let i = 0; i < text.length; i++) {
      if (data[i] !== text.charCodeAt(i)) {
        return false;
      }
    }
    return true;
  }
}
