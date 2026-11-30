/**
 * NAPI bindings for liblansync.so (LAN Sync HarmonyOS client).
 */
export const isReady: () => boolean;

/** Create/reuse client under dataDir. Returns true on success. */
export const initClient: (dataDir: string, displayName: string) => boolean;

/** Last native error message (may be empty). */
export const lastError: () => string;

/** Discover servers; returns JSON array string of candidates. */
export const discover: (timeoutMs: number) => string;

/** Add manual host; returns candidate JSON object string or empty. */
export const addManual: (host: string, port: number) => string;

/** Pair with server_id + passcode. 在后台线程执行，避免卡住 UI。 */
export const pair: (serverId: string, passcode: string) => Promise<boolean>;

/** Connect session + sync once on a worker thread; returns summary JSON. */
export const syncOnce: () => Promise<string>;

/** Enqueue LocalChange JSON array into native outbox. Returns count or <0. */
export const enqueueChanges: (changesJson: string) => number;

/** Download one audio file by file_id; returns summary JSON including local path. */
export const downloadFile: (fileId: string) => Promise<string>;

/** Persisted pairing JSON (`{}` if unpaired). */
export const pairingStatus: () => string;

/** Unpair current server. */
export const unpair: () => boolean;

/**
 * 注册内容落库回调。参数：(requestId, isSnapshot, payloadJson)。
 * 处理完成后必须调用 completeApply(requestId, resultJson)。
 */
export const setApplyHandler: (
  handler: (requestId: number, isSnapshot: boolean, payloadJson: string) => void
) => boolean;

/** 完成一次 apply（供 setApplyHandler 异步回写结果）。 */
export const completeApply: (requestId: number, resultJson: string) => boolean;
