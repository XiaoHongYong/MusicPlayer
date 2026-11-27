/**
 * 纯 ArkTS MD5，供 MLProtocol V1 包校验使用。
 */
export class Md5 {
  static digest(data: Uint8Array): Uint8Array {
    const s: number[] = [
      7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
      5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
      4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
      6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
    ];
    const k: number[] = new Array<number>(64);
    for (let i = 0; i < 64; i++) {
      k[i] = Math.floor(Math.abs(Math.sin(i + 1)) * 0x100000000) | 0;
    }

    const bitLen: number = data.length * 8;
    const withOne: number = data.length + 1;
    let totalLen: number = withOne;
    while (totalLen % 64 !== 56) {
      totalLen++;
    }
    totalLen += 8;

    const msg: Uint8Array = new Uint8Array(totalLen);
    msg.set(data, 0);
    msg[data.length] = 0x80;
    const view: DataView = new DataView(msg.buffer);
    view.setUint32(totalLen - 8, bitLen >>> 0, true);
    view.setUint32(totalLen - 4, Math.floor(bitLen / 0x100000000) >>> 0, true);

    let a0: number = 0x67452301;
    let b0: number = 0xEFCDAB89;
    let c0: number = 0x98BADCFE;
    let d0: number = 0x10325476;

    for (let offset = 0; offset < totalLen; offset += 64) {
      const m: number[] = new Array<number>(16);
      for (let j = 0; j < 16; j++) {
        m[j] = view.getUint32(offset + j * 4, true);
      }
      let a: number = a0;
      let b: number = b0;
      let c: number = c0;
      let d: number = d0;
      for (let i = 0; i < 64; i++) {
        let f: number = 0;
        let g: number = 0;
        if (i < 16) {
          f = (b & c) | (~b & d);
          g = i;
        } else if (i < 32) {
          f = (d & b) | (~d & c);
          g = (5 * i + 1) % 16;
        } else if (i < 48) {
          f = b ^ c ^ d;
          g = (3 * i + 5) % 16;
        } else {
          f = c ^ (b | ~d);
          g = (7 * i) % 16;
        }
        const tmp: number = d;
        d = c;
        c = b;
        const sum: number = (a + f + k[i] + m[g]) | 0;
        b = (b + Md5.rotateLeft(sum, s[i])) | 0;
        a = tmp;
      }
      a0 = (a0 + a) | 0;
      b0 = (b0 + b) | 0;
      c0 = (c0 + c) | 0;
      d0 = (d0 + d) | 0;
    }

    const out: Uint8Array = new Uint8Array(16);
    const outView: DataView = new DataView(out.buffer);
    outView.setUint32(0, a0 >>> 0, true);
    outView.setUint32(4, b0 >>> 0, true);
    outView.setUint32(8, c0 >>> 0, true);
    outView.setUint32(12, d0 >>> 0, true);
    return out;
  }

  private static rotateLeft(x: number, n: number): number {
    return ((x << n) | (x >>> (32 - n))) | 0;
  }
}
