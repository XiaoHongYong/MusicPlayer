import { ByteUtil } from './ByteUtil';
import { Md5 } from './Md5';

/** 与桌面端 CMLPacketWrapper / MLEncodePacketV1 对齐。 */
export class MlPacket {
  static readonly VERSION_V1: number = 2;
  static readonly HEADER_SIZE: number = 22;
  static readonly ACCOUNT_ID: number = 4;
  static readonly ACCOUNT_PASSWORD: string = 'Mlv1clt4.0';

  static wrap(payload: Uint8Array): Uint8Array {
    const passwordBytes: Uint8Array = ByteUtil.encodeUtf8(MlPacket.ACCOUNT_PASSWORD);
    const md5Input: Uint8Array = ByteUtil.concat([payload, passwordBytes]);
    const digest: Uint8Array = Md5.digest(md5Input);

    let sum: number = 0;
    for (let i = 0; i < payload.length; i++) {
      sum += payload[i];
    }
    const xor: number = payload.length > 0 ? Math.floor(sum / payload.length) & 0xFF : 0;

    const xored: Uint8Array = new Uint8Array(payload.length);
    for (let i = 0; i < payload.length; i++) {
      xored[i] = payload[i] ^ xor;
    }

    const header: Uint8Array = new Uint8Array(MlPacket.HEADER_SIZE);
    header[0] = MlPacket.VERSION_V1;
    header[1] = xor;
    header[2] = MlPacket.ACCOUNT_ID & 0xFF;
    header[3] = (MlPacket.ACCOUNT_ID >>> 8) & 0xFF;
    header[4] = (MlPacket.ACCOUNT_ID >>> 16) & 0xFF;
    header[5] = (MlPacket.ACCOUNT_ID >>> 24) & 0xFF;
    header.set(digest, 6);
    return ByteUtil.concat([header, xored]);
  }

  static unwrap(packet: Uint8Array): Uint8Array {
    if (packet.length <= MlPacket.HEADER_SIZE) {
      throw new Error('歌词协议包过短');
    }
    if (packet[0] !== MlPacket.VERSION_V1) {
      throw new Error(`不支持的歌词协议版本: ${packet[0]}`);
    }

    const xor: number = packet[1];
    const accountId: number = ByteUtil.u32FromLe(packet, 2);
    if (accountId !== MlPacket.ACCOUNT_ID) {
      throw new Error(`未知歌词协议账号: ${accountId}`);
    }

    const body: Uint8Array = new Uint8Array(packet.length - MlPacket.HEADER_SIZE);
    for (let i = 0; i < body.length; i++) {
      body[i] = packet[i + MlPacket.HEADER_SIZE] ^ xor;
    }

    const passwordBytes: Uint8Array = ByteUtil.encodeUtf8(MlPacket.ACCOUNT_PASSWORD);
    const md5Input: Uint8Array = ByteUtil.concat([body, passwordBytes]);
    const digest: Uint8Array = Md5.digest(md5Input);
    const expected: Uint8Array = packet.subarray(6, 22);
    if (!ByteUtil.equal(digest, expected)) {
      throw new Error('歌词协议包校验失败');
    }
    return body;
  }
}
