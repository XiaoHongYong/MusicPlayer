import { hapTasks } from '@ohos/hvigor-ohos-plugin';
import { execFileSync } from 'child_process';
import * as fs from 'fs';
import * as path from 'path';

/**
 * DevEco Run / Deploy：自动交叉编译 liblan_sync（缺库时）。
 * 脚本自身会跳过已存在的产物；LAN_SYNC_FORCE=1 可强制重编。
 */
function ensureLanSyncNative(): void {
  const entryDir = __dirname;
  const repoRoot = path.resolve(entryDir, '../..');
  const script = path.join(repoRoot, 'tools/build_lan_sync_ohos.sh');
  if (!fs.existsSync(script)) {
    console.warn(`[lan-sync] skip: missing ${script}`);
    return;
  }

  const abis = new Set<string>(['arm64-v8a']);
  const libsRoot = path.join(entryDir, 'libs');
  if (fs.existsSync(libsRoot)) {
    for (const name of fs.readdirSync(libsRoot)) {
      if (['arm64-v8a', 'armeabi-v7a', 'x86_64'].includes(name)) {
        abis.add(name);
      }
    }
  }

  for (const abi of abis) {
    console.info(`[lan-sync] ensure native library for ${abi}...`);
    try {
      execFileSync('bash', [script, abi], {
        cwd: repoRoot,
        stdio: 'inherit',
        env: process.env,
      });
    } catch (e) {
      console.warn(`[lan-sync] auto-build failed for ${abi}; NAPI may fall back to stub.`);
      console.warn(e);
    }
  }
}

ensureLanSyncNative();

export default {
  system: hapTasks, /* Built-in plugin of Hvigor. It cannot be modified. */
  plugins: []       /* Custom plugin to extend the functionality of Hvigor. */
};
