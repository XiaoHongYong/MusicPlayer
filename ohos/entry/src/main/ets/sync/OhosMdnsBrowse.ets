import { mdns } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';

const TAG = 'OhosMdnsBrowse';

/** 与桌面端 `MDNS_SERVICE_TYPE` 对齐；鸿蒙 API 不要带 `.local.` 后缀。 */
const LAN_SYNC_SERVICE_TYPE = '_lansync._tcp';

export interface OhosMdnsHit {
  serviceName: string;
  host: string;
  port: number;
  /** TXT 原始键值，便于对照 sid/product/fp。 */
  attributes: Record<string, string>;
}

/**
 * 使用系统 NetworkKit mDNS 发现 LAN Sync 服务。
 * 鸿蒙上第三方进程直接绑 5353 组播（mdns-sd）通常收不到包，必须走此 API。
 */
function attrValueToString(raw: number[] | string | undefined): string {
  if (raw === undefined) {
    return '';
  }
  if (typeof raw === 'string') {
    return raw;
  }
  let s = '';
  for (let j = 0; j < raw.length; j++) {
    s += String.fromCharCode(raw[j]);
  }
  return s;
}

export function browseLanSyncServers(
  context: common.Context,
  timeoutMs: number
): Promise<OhosMdnsHit[]> {
  return new Promise<OhosMdnsHit[]>((resolvePromise) => {
    const hits: OhosMdnsHit[] = [];
    const seen = new Set<string>();
    let discovery: mdns.DiscoveryService | undefined = undefined;
    let finished = false;
    let pendingResolve = 0;
    let timedOut = false;

    const finish = (reason: string): void => {
      if (finished) {
        return;
      }
      if (timedOut && pendingResolve > 0 && reason === 'timeout') {
        // 再等一会解析回调
        setTimeout(() => {
          finish('timeout-grace');
        }, 800);
        return;
      }
      finished = true;
      try {
        discovery?.stopSearchingMDNS();
      } catch (_e) {
        // ignore
      }
      Logger.info(TAG, `browse finish reason=${reason} count=${hits.length} pending=${pendingResolve}`);
      resolvePromise(hits);
    };

    try {
      discovery = mdns.createDiscoveryService(context, LAN_SYNC_SERVICE_TYPE);
    } catch (e) {
      const err = e as BusinessError;
      Logger.error(TAG, `createDiscoveryService failed: code=${err.code} msg=${err.message}`);
      resolvePromise([]);
      return;
    }

    discovery.on('discoveryStart', (data: mdns.DiscoveryEventInfo) => {
      Logger.info(TAG, `discoveryStart ${JSON.stringify(data)}`);
    });
    discovery.on('discoveryStop', (data: mdns.DiscoveryEventInfo) => {
      Logger.info(TAG, `discoveryStop ${JSON.stringify(data)}`);
    });
    discovery.on('serviceFound', (info: mdns.LocalServiceInfo) => {
      Logger.info(TAG, `serviceFound name=${info.serviceName} type=${info.serviceType}`);
      pendingResolve += 1;
      mdns.resolveLocalService(context, info, (err: BusinessError, resolved: mdns.LocalServiceInfo) => {
        pendingResolve -= 1;
        if (err) {
          Logger.warn(TAG, `resolve failed name=${info.serviceName} code=${err.code} msg=${err.message}`);
          if (timedOut && pendingResolve <= 0) {
            finish('all-resolved');
          }
          return;
        }
        let host = resolved.host?.address ?? '';
        let port = resolved.port ?? 0;
        const colon = host.lastIndexOf(':');
        if (colon > 0 && host.indexOf(':') === colon && host.indexOf('[') < 0) {
          const extra = Number.parseInt(host.substring(colon + 1), 10);
          host = host.substring(0, colon);
          if ((port <= 0 || Number.isNaN(port)) && extra > 0) {
            port = extra;
          }
        }
        Logger.info(
          TAG,
          `resolved name=${resolved.serviceName} host=${host} port=${port} attrs=${JSON.stringify(resolved.serviceAttribute)}`
        );
        if (host.length > 0 && port > 0) {
          const key = `${host}:${port}`;
          if (!seen.has(key)) {
            seen.add(key);
            const attributes: Record<string, string> = {};
            const attrs = resolved.serviceAttribute;
            if (attrs) {
              for (let i = 0; i < attrs.length; i++) {
                const a = attrs[i];
                const keyName = `${a.key ?? ''}`;
                if (keyName.length === 0) {
                  continue;
                }
                attributes[keyName] = attrValueToString(a.value as number[]);
              }
            }
            hits.push({
              serviceName: `${resolved.serviceName ?? info.serviceName}`,
              host,
              port,
              attributes,
            });
          }
        }
        if (timedOut && pendingResolve <= 0) {
          finish('all-resolved');
        }
      });
    });
    discovery.on('serviceLost', (info: mdns.LocalServiceInfo) => {
      Logger.info(TAG, `serviceLost name=${info.serviceName}`);
    });

    try {
      discovery.startSearchingMDNS();
      Logger.info(TAG, `startSearchingMDNS type=${LAN_SYNC_SERVICE_TYPE} timeoutMs=${timeoutMs}`);
    } catch (e) {
      const err = e as BusinessError;
      Logger.error(TAG, `startSearchingMDNS failed: code=${err.code} msg=${err.message}`);
      finish('start-failed');
      return;
    }

    setTimeout(() => {
      timedOut = true;
      finish('timeout');
    }, timeoutMs);
  });
}
