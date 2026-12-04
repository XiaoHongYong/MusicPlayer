#include "napi/native_api.h"

#include <atomic>
#include <cctype>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <unordered_map>
#include <vector>

#include "hilog/log.h"

#ifndef LANSYNC_STUB
#include "lan_sync.h"
#endif

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "LanSyncNapi"

namespace {

void ensureDir(const std::string &path);

std::mutex g_mu;
/** 串行化所有会 block_on 的客户端调用，避免对同一 tokio runtime 并发 block_on 死锁。 */
std::mutex g_clientOpMu;
std::string g_lastError;

struct ApplyJob {
    uint64_t id = 0;
    bool isSnapshot = true;
    std::string payload;
    std::string result;
    bool done = false;
    std::mutex mu;
    std::condition_variable cv;
};

std::mutex g_applyMu;
std::unordered_map<uint64_t, ApplyJob *> g_applyJobs;
std::atomic<uint64_t> g_applySeq{1};
napi_threadsafe_function g_applyTsfn = nullptr;

struct ApplyTsfnData {
    uint64_t id = 0;
    bool isSnapshot = true;
    std::string payload;
};

void ApplyTsfnCallJs(napi_env env, napi_value jsCallback, void * /*context*/, void *data) {
    auto *d = static_cast<ApplyTsfnData *>(data);
    if (!d) {
        return;
    }
    if (!env || !jsCallback) {
        delete d;
        return;
    }
    napi_value argv[3];
    napi_create_int64(env, (int64_t)d->id, &argv[0]);
    napi_get_boolean(env, d->isSnapshot, &argv[1]);
    napi_create_string_utf8(env, d->payload.c_str(), d->payload.size(), &argv[2]);
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    napi_value result = nullptr;
    napi_status st = napi_call_function(env, undefined, jsCallback, 3, argv, &result);
    if (st != napi_ok) {
        OH_LOG_ERROR(LOG_APP, "apply tsfn call failed");
    }
    delete d;
}

#ifndef LANSYNC_STUB
LanSyncHandle *g_client = nullptr;

std::string takeCString(char *p) {
    if (!p) {
        return {};
    }
    std::string s(p);
    lansync_free(p);
    return s;
}

void setLastError(const std::string &msg) {
    g_lastError = msg;
}

std::string waitApplyResult(uint64_t id, int timeoutMs) {
    ApplyJob *job = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_applyMu);
        auto it = g_applyJobs.find(id);
        if (it != g_applyJobs.end()) {
            job = it->second;
        }
    }
    if (!job) {
        return "{}";
    }
    std::unique_lock<std::mutex> lock(job->mu);
    job->cv.wait_for(lock, std::chrono::milliseconds(timeoutMs), [&] { return job->done; });
    std::string out = job->done ? job->result : std::string();
    {
        std::lock_guard<std::mutex> glock(g_applyMu);
        g_applyJobs.erase(id);
    }
    delete job;
    return out;
}

bool dispatchApply(bool isSnapshot, const char *payload, char **out_json, const char *fallback) {
    if (!out_json) {
        return false;
    }
    if (!g_applyTsfn || !payload) {
        *out_json = lansync_alloc_string(fallback);
        return *out_json != nullptr;
    }
    auto *job = new ApplyJob();
    job->id = g_applySeq.fetch_add(1);
    job->isSnapshot = isSnapshot;
    job->payload = payload;
    {
        std::lock_guard<std::mutex> lock(g_applyMu);
        g_applyJobs[job->id] = job;
    }
    auto *data = new ApplyTsfnData();
    data->id = job->id;
    data->isSnapshot = isSnapshot;
    data->payload = payload;
    napi_status st = napi_call_threadsafe_function(g_applyTsfn, data, napi_tsfn_blocking);
    if (st != napi_ok) {
        OH_LOG_ERROR(LOG_APP, "napi_call_threadsafe_function failed");
        {
            std::lock_guard<std::mutex> lock(g_applyMu);
            g_applyJobs.erase(job->id);
        }
        delete data;
        delete job;
        *out_json = lansync_alloc_string(fallback);
        return *out_json != nullptr;
    }
    std::string result = waitApplyResult(job->id, 120000);
    // waitApplyResult 已 delete job
    if (result.empty()) {
        result = fallback;
    }
    *out_json = lansync_alloc_string(result.c_str());
    return *out_json != nullptr;
}

int cbCollections(void * /*userdata*/, char **out_json) {
    static const char *kJson =
        "["
        "{\"name\":\"music_tracks\",\"schema_version\":1},"
        "{\"name\":\"music_playlists\",\"schema_version\":1},"
        "{\"name\":\"music_playlist_tracks\",\"schema_version\":1},"
        "{\"name\":\"music_favorites\",\"schema_version\":1},"
        "{\"name\":\"music_ratings\",\"schema_version\":1},"
        "{\"name\":\"music_play_history\",\"schema_version\":1},"
        "{\"name\":\"music_lyrics\",\"schema_version\":1}"
        "]";
    *out_json = lansync_alloc_string(kJson);
    return *out_json ? 0 : -1;
}

int cbReadSnapshot(void * /*userdata*/, const char * /*collection*/, const char * /*cursor*/,
                   size_t /*limit*/, char **out_json) {
    *out_json = lansync_alloc_string("{\"items\":[],\"next_cursor\":null,\"done\":true}");
    return *out_json ? 0 : -1;
}

int cbApplySnapshot(void * /*userdata*/, const char *items_json, const char * /*context_json*/,
                    char **out_json) {
    return dispatchApply(true, items_json ? items_json : "[]", out_json, "{\"status\":\"applied\"}") ? 0 : -1;
}

int cbApplyChanges(void * /*userdata*/, const char *changes_json, const char * /*context_json*/,
                   char **out_json) {
    return dispatchApply(false, changes_json ? changes_json : "[]", out_json, "{\"results\":[]}") ? 0 : -1;
}

/** 客户端落盘：按 file_id 写入 dataDir/files/。 */
struct RecvFile {
    FILE *fp = nullptr;
    std::string finalPath;
    std::string tmpPath;
    uint64_t size = 0;
    uint64_t chunkSize = 1024ull * 1024ull;
    uint32_t totalChunks = 0;
};

struct FileClientState {
    std::string filesRoot;
    std::mutex mu;
    std::unordered_map<std::string, RecvFile> open;
    std::string lastCompletedPath;
};

FileClientState *g_fileState = nullptr;

std::string toLowerHex(std::string s) {
    for (char &c : s) {
        if (c >= 'A' && c <= 'F') {
            c = static_cast<char>(c - 'A' + 'a');
        }
    }
    return s;
}

bool pathExists(const std::string &path) {
    if (path.empty()) {
        return false;
    }
    struct stat st {};
    return stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

/** 内容寻址路径：files/by-sha/{sha256}.audio|.jpg；不依赖数据库存 hash。 */
std::string byShaPath(const std::string &filesRoot, const std::string &sha, const char *ext) {
    return filesRoot + "by-sha/" + sha + ext;
}

std::string safeFileIdName(const std::string &id) {
    std::string out;
    out.reserve(id.size());
    for (unsigned char c : id) {
        if (std::isalnum(c) || c == '-' || c == '_' || c == '.') {
            out.push_back(static_cast<char>(c));
        } else {
            out.push_back('_');
        }
    }
    if (out.size() > 160) {
        out = out.substr(0, 140) + "_" + std::to_string(id.size());
    }
    if (out.empty()) {
        out = "file";
    }
    return out;
}

std::string jsonExtractString(const char *json, const char *key) {
    if (!json || !key) {
        return {};
    }
    std::string pattern = std::string("\"") + key + "\"";
    const char *p = std::strstr(json, pattern.c_str());
    if (!p) {
        return {};
    }
    p += pattern.size();
    while (*p && (*p == ' ' || *p == '\t' || *p == ':' || *p == '\n' || *p == '\r')) {
        ++p;
    }
    if (*p != '"') {
        return {};
    }
    ++p;
    std::string out;
    while (*p && *p != '"') {
        if (*p == '\\' && p[1]) {
            out.push_back(p[1]);
            p += 2;
            continue;
        }
        out.push_back(*p++);
    }
    return out;
}

uint64_t jsonExtractUint(const char *json, const char *key) {
    if (!json || !key) {
        return 0;
    }
    std::string pattern = std::string("\"") + key + "\"";
    const char *p = std::strstr(json, pattern.c_str());
    if (!p) {
        return 0;
    }
    p += pattern.size();
    while (*p && (*p == ' ' || *p == '\t' || *p == ':' || *p == '\n' || *p == '\r')) {
        ++p;
    }
    return static_cast<uint64_t>(std::strtoull(p, nullptr, 10));
}

void closeRecvFile(RecvFile &rf) {
    if (rf.fp) {
        std::fclose(rf.fp);
        rf.fp = nullptr;
    }
}

int cbFileBegin(void *userdata, const char *meta_json) {
    auto *st = static_cast<FileClientState *>(userdata);
    if (!st || !meta_json) {
        return -1;
    }
    if (st->filesRoot.empty()) {
        OH_LOG_ERROR(LOG_APP, "file_begin failed: filesRoot empty");
        return -1;
    }
    std::string fileId = jsonExtractString(meta_json, "file_id");
    if (fileId.empty()) {
        OH_LOG_ERROR(LOG_APP, "file_begin failed: empty file_id in meta");
        return -1;
    }
    // cover:{id} → .jpg；音频 → .audio。有 sha256 时按内容寻址落盘，便于复用。
    const char *ext = (fileId.size() >= 6 && fileId.compare(0, 6, "cover:") == 0) ? ".jpg" : ".audio";
    std::string sha = toLowerHex(jsonExtractString(meta_json, "sha256"));
    // prepare 已算 sha256：本地 by-sha 已有则复用，返回 1 跳过分块传输。
    if (!sha.empty()) {
        std::string existing = byShaPath(st->filesRoot, sha, ext);
        if (pathExists(existing)) {
            std::lock_guard<std::mutex> lock(st->mu);
            st->lastCompletedPath = existing;
            OH_LOG_INFO(LOG_APP, "file_begin reuse sha=%{public}s path=%{public}s id=%{public}s",
                        sha.c_str(), existing.c_str(), fileId.c_str());
            return 1;
        }
    }
    ensureDir(st->filesRoot);
    std::string finalPath;
    if (!sha.empty()) {
        ensureDir(st->filesRoot + "by-sha");
        finalPath = byShaPath(st->filesRoot, sha, ext);
    } else {
        finalPath = st->filesRoot + safeFileIdName(fileId) + ext;
    }
    std::string tmpPath = finalPath + ".part";
    FILE *fp = std::fopen(tmpPath.c_str(), "wb+");
    if (!fp) {
        OH_LOG_ERROR(LOG_APP, "file_begin open failed path=%{public}s", tmpPath.c_str());
        return -1;
    }
    RecvFile rf;
    rf.fp = fp;
    rf.finalPath = finalPath;
    rf.tmpPath = tmpPath;
    rf.size = jsonExtractUint(meta_json, "size");
    rf.chunkSize = jsonExtractUint(meta_json, "chunk_size");
    if (rf.chunkSize == 0) {
        rf.chunkSize = 1024ull * 1024ull;
    }
    rf.totalChunks = static_cast<uint32_t>(jsonExtractUint(meta_json, "total_chunks"));
    {
        std::lock_guard<std::mutex> lock(st->mu);
        auto it = st->open.find(fileId);
        if (it != st->open.end()) {
            closeRecvFile(it->second);
            std::remove(it->second.tmpPath.c_str());
        }
        st->open[fileId] = rf;
    }
    OH_LOG_INFO(LOG_APP, "file_begin id=%{public}s size=%{public}llu", fileId.c_str(),
                (unsigned long long)rf.size);
    return 0;
}

int cbFileWriteChunk(void *userdata, const char *file_id, uint32_t chunk_index, const uint8_t *data,
                     size_t len) {
    auto *st = static_cast<FileClientState *>(userdata);
    if (!st || !file_id) {
        return -1;
    }
    std::lock_guard<std::mutex> lock(st->mu);
    auto it = st->open.find(file_id);
    if (it == st->open.end() || !it->second.fp) {
        return -1;
    }
    RecvFile &rf = it->second;
    long offset = static_cast<long>(static_cast<uint64_t>(chunk_index) * rf.chunkSize);
    if (std::fseek(rf.fp, offset, SEEK_SET) != 0) {
        return -1;
    }
    if (len > 0) {
        if (!data || std::fwrite(data, 1, len, rf.fp) != len) {
            return -1;
        }
    }
    return 0;
}

int cbFileComplete(void *userdata, const char *file_id, const char *sha256_hex) {
    auto *st = static_cast<FileClientState *>(userdata);
    if (!st || !file_id) {
        return -1;
    }
    std::string finalPath;
    std::string tmpPath;
    {
        std::lock_guard<std::mutex> lock(st->mu);
        auto it = st->open.find(file_id);
        if (it == st->open.end()) {
            return -1;
        }
        closeRecvFile(it->second);
        finalPath = it->second.finalPath;
        tmpPath = it->second.tmpPath;
        st->open.erase(it);
    }
    std::remove(finalPath.c_str());
    if (std::rename(tmpPath.c_str(), finalPath.c_str()) != 0) {
        OH_LOG_ERROR(LOG_APP, "file_complete rename failed %{public}s", finalPath.c_str());
        std::remove(tmpPath.c_str());
        return -1;
    }
    {
        std::lock_guard<std::mutex> lock(st->mu);
        st->lastCompletedPath = finalPath;
    }
    (void)sha256_hex;
    OH_LOG_INFO(LOG_APP, "file_complete path=%{public}s", finalPath.c_str());
    return 0;
}

int cbFileAbort(void *userdata, const char *file_id) {
    auto *st = static_cast<FileClientState *>(userdata);
    if (!st || !file_id) {
        return -1;
    }
    std::lock_guard<std::mutex> lock(st->mu);
    auto it = st->open.find(file_id);
    if (it == st->open.end()) {
        return 0;
    }
    closeRecvFile(it->second);
    std::remove(it->second.tmpPath.c_str());
    st->open.erase(it);
    return 0;
}

HostNodeCallbacks makeCallbacks() {
    HostNodeCallbacks cb{};
    std::memset(&cb, 0, sizeof(cb));
    if (!g_fileState) {
        g_fileState = new FileClientState();
    }
    cb.userdata = g_fileState;
    cb.collections = cbCollections;
    cb.read_snapshot = cbReadSnapshot;
    cb.apply_snapshot = cbApplySnapshot;
    cb.apply_changes = cbApplyChanges;
    cb.file_begin = cbFileBegin;
    cb.file_write_chunk = cbFileWriteChunk;
    cb.file_complete = cbFileComplete;
    cb.file_abort = cbFileAbort;
    return cb;
}
#endif

void ensureDir(const std::string &path) {
    std::string cur;
    for (size_t i = 0; i < path.size(); ++i) {
        cur.push_back(path[i]);
        if (path[i] == '/' && cur.size() > 1) {
            mkdir(cur.c_str(), 0755);
        }
    }
    if (!cur.empty() && cur.back() != '/') {
        mkdir(cur.c_str(), 0755);
    }
}

void splitHostPort(std::string &host, int32_t &port) {
    if (host.empty()) {
        return;
    }
    if (host.front() == '[') {
        auto close = host.find(']');
        if (close != std::string::npos) {
            std::string inner = host.substr(1, close - 1);
            std::string rest = host.substr(close + 1);
            host = inner;
            if (rest.size() > 1 && rest.front() == ':') {
                int extra = std::atoi(rest.c_str() + 1);
                if (extra > 0 && extra <= 65535) {
                    port = extra;
                }
            }
        }
        return;
    }
    auto colon = host.rfind(':');
    if (colon == std::string::npos || host.find(':') != colon) {
        return;
    }
    std::string extra = host.substr(colon + 1);
    if (extra.empty()) {
        return;
    }
    for (char c : extra) {
        if (!std::isdigit(static_cast<unsigned char>(c))) {
            return;
        }
    }
    int extraPort = std::atoi(extra.c_str());
    host = host.substr(0, colon);
    if (extraPort > 0 && extraPort <= 65535) {
        port = extraPort;
    }
}

bool readUtf8Arg(napi_env env, napi_value v, std::string &out) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok) {
        return false;
    }
    // OHOS libc++ 的 string::data() 为 const char*，需用可写缓冲
    std::vector<char> buf(len + 1, '\0');
    size_t written = 0;
    if (napi_get_value_string_utf8(env, v, buf.data(), buf.size(), &written) != napi_ok) {
        return false;
    }
    out.assign(buf.data(), written);
    return true;
}

napi_value MakeInt32(napi_env env, int32_t v) {
    napi_value out = nullptr;
    napi_create_int32(env, v, &out);
    return out;
}

napi_value MakeBool(napi_env env, bool v) {
    napi_value out;
    napi_get_boolean(env, v, &out);
    return out;
}

napi_value MakeString(napi_env env, const std::string &s) {
    napi_value out;
    napi_create_string_utf8(env, s.c_str(), s.size(), &out);
    return out;
}

napi_value IsReady(napi_env env, napi_callback_info /*info*/) {
#ifdef LANSYNC_STUB
    OH_LOG_WARN(LOG_APP, "isReady=false (LANSYNC_STUB)");
    return MakeBool(env, false);
#else
    OH_LOG_INFO(LOG_APP, "isReady=true");
    return MakeBool(env, true);
#endif
}

napi_value LastError(napi_env env, napi_callback_info /*info*/) {
    std::lock_guard<std::mutex> lock(g_mu);
    return MakeString(env, g_lastError);
}

napi_value InitClient(napi_env env, napi_callback_info info) {
#ifdef LANSYNC_STUB
    (void)info;
    std::lock_guard<std::mutex> lock(g_mu);
    g_lastError = "LANSYNC_STUB: liblan_sync was not linked";
    return MakeBool(env, false);
#else
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) {
        std::lock_guard<std::mutex> lock(g_mu);
        g_lastError = "initClient requires dataDir";
        return MakeBool(env, false);
    }
    std::string dataDir;
    std::string displayName = "MusicPlayer";
    if (!readUtf8Arg(env, args[0], dataDir) || dataDir.empty()) {
        std::lock_guard<std::mutex> lock(g_mu);
        g_lastError = "invalid dataDir";
        return MakeBool(env, false);
    }
    if (argc >= 2) {
        readUtf8Arg(env, args[1], displayName);
    }
    if (dataDir.back() != '/' && dataDir.back() != '\\') {
        dataDir.push_back('/');
    }
    ensureDir(dataDir);

    std::lock_guard<std::mutex> lock(g_mu);
    if (g_client) {
        // 复用句柄时仍刷新 filesRoot，避免首次创建时目录未就绪。
        if (!g_fileState) {
            g_fileState = new FileClientState();
        }
        g_fileState->filesRoot = dataDir + "files/";
        ensureDir(g_fileState->filesRoot);
        g_lastError.clear();
        OH_LOG_INFO(LOG_APP, "initClient reuse existing handle dir=%{public}s files=%{public}s",
                    dataDir.c_str(), g_fileState->filesRoot.c_str());
        return MakeBool(env, true);
    }
    OH_LOG_INFO(LOG_APP, "initClient create dir=%{public}s name=%{public}s", dataDir.c_str(),
                displayName.c_str());
    auto cb = makeCallbacks();
    if (g_fileState) {
        g_fileState->filesRoot = dataDir + "files/";
        ensureDir(g_fileState->filesRoot);
        OH_LOG_INFO(LOG_APP, "initClient filesRoot=%{public}s", g_fileState->filesRoot.c_str());
    }
    g_client = lansync_client_create(dataDir.c_str(), displayName.c_str(), "phone", cb);
    if (!g_client) {
        g_lastError = takeCString(lansync_last_error());
        if (g_lastError.empty()) {
            g_lastError = "lansync_client_create failed";
        }
        OH_LOG_ERROR(LOG_APP, "initClient failed: %{public}s", g_lastError.c_str());
        return MakeBool(env, false);
    }
    g_lastError.clear();
    OH_LOG_INFO(LOG_APP, "initClient ok");
    return MakeBool(env, true);
#endif
}

napi_value Discover(napi_env env, napi_callback_info info) {
#ifdef LANSYNC_STUB
    (void)info;
    return MakeString(env, "[]");
#else
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t timeoutMs = 4000;
    if (argc >= 1) {
        napi_get_value_int32(env, args[0], &timeoutMs);
    }
    if (timeoutMs < 500) {
        timeoutMs = 500;
    }
    if (timeoutMs > 30000) {
        timeoutMs = 30000;
    }

    std::lock_guard<std::mutex> lock(g_mu);
    if (!g_client) {
        g_lastError = "client not initialized";
        OH_LOG_ERROR(LOG_APP, "discover: client not initialized");
        return MakeString(env, "[]");
    }
    OH_LOG_INFO(LOG_APP, "discover begin timeoutMs=%{public}d", timeoutMs);
    char *out = nullptr;
    int rc = lansync_client_discover(g_client, (uint64_t)timeoutMs, &out);
    if (rc != 0) {
        g_lastError = takeCString(lansync_last_error());
        if (g_lastError.empty()) {
            g_lastError = "discover failed rc=" + std::to_string(rc);
        }
        OH_LOG_ERROR(LOG_APP, "discover failed: %{public}s", g_lastError.c_str());
        return MakeString(env, "[]");
    }
    g_lastError.clear();
    std::string json = takeCString(out);
    if (json.empty()) {
        json = "[]";
    }
    OH_LOG_INFO(LOG_APP, "discover ok json=%{public}s", json.c_str());
    return MakeString(env, json);
#endif
}

napi_value AddManual(napi_env env, napi_callback_info info) {
#ifdef LANSYNC_STUB
    (void)info;
    return MakeString(env, "");
#else
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string host;
    int32_t port = 18443;
    if (argc < 1 || !readUtf8Arg(env, args[0], host) || host.empty()) {
        std::lock_guard<std::mutex> lock(g_mu);
        g_lastError = "host required";
        return MakeString(env, "");
    }
    if (argc >= 2) {
        napi_get_value_int32(env, args[1], &port);
    }
    splitHostPort(host, port);
    if (port <= 0 || port > 65535) {
        port = 18443;
    }

    LanSyncHandle *client = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mu);
        if (!g_client) {
            g_lastError = "client not initialized";
            return MakeString(env, "");
        }
        client = g_client;
    }
    std::lock_guard<std::mutex> opLock(g_clientOpMu);
    char *out = nullptr;
    int rc = lansync_client_add_manual(client, host.c_str(), (uint16_t)port, &out);
    std::lock_guard<std::mutex> lock(g_mu);
    if (rc != 0) {
        g_lastError = takeCString(lansync_last_error());
        if (g_lastError.empty()) {
            g_lastError = "add_manual failed";
        }
        return MakeString(env, "");
    }
    g_lastError.clear();
    return MakeString(env, takeCString(out));
#endif
}

struct PairWork {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string serverId;
    std::string passcode;
    bool ok = false;
    std::string error;
};

void PairExecute(napi_env /*env*/, void *data) {
    auto *w = static_cast<PairWork *>(data);
#ifdef LANSYNC_STUB
    w->ok = false;
    w->error = "LANSYNC_STUB";
#else
    std::lock_guard<std::mutex> lock(g_mu);
    if (!g_client) {
        w->ok = false;
        w->error = "client not initialized";
        return;
    }
    OH_LOG_INFO(LOG_APP, "pair begin sid=%{public}s", w->serverId.c_str());
    int rc = lansync_client_pair(g_client, w->serverId.c_str(), w->passcode.c_str());
    if (rc != 0) {
        w->ok = false;
        w->error = takeCString(lansync_last_error());
        if (w->error.empty()) {
            w->error = "pair failed rc=" + std::to_string(rc);
        }
        OH_LOG_ERROR(LOG_APP, "pair failed: %{public}s", w->error.c_str());
        return;
    }
    w->ok = true;
    OH_LOG_INFO(LOG_APP, "pair ok sid=%{public}s", w->serverId.c_str());
#endif
}

void PairComplete(napi_env env, napi_status /*status*/, void *data) {
    auto *w = static_cast<PairWork *>(data);
    {
        std::lock_guard<std::mutex> lock(g_mu);
        g_lastError = w->ok ? std::string() : w->error;
    }
    napi_value result = MakeBool(env, w->ok);
    napi_resolve_deferred(env, w->deferred, result);
    napi_delete_async_work(env, w->work);
    delete w;
}

napi_value Pair(napi_env env, napi_callback_info info) {
    napi_deferred deferred = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &deferred, &promise);

    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto *w = new PairWork();
    w->deferred = deferred;
    if (argc < 2 || !readUtf8Arg(env, args[0], w->serverId) || !readUtf8Arg(env, args[1], w->passcode)
        || w->serverId.empty() || w->passcode.empty()) {
        w->ok = false;
        w->error = "serverId and passcode required";
        napi_value result = MakeBool(env, false);
        {
            std::lock_guard<std::mutex> lock(g_mu);
            g_lastError = w->error;
        }
        napi_resolve_deferred(env, deferred, result);
        delete w;
        return promise;
    }

    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "lanSyncPair", NAPI_AUTO_LENGTH, &resourceName);
    napi_status st = napi_create_async_work(env, nullptr, resourceName, PairExecute, PairComplete, w, &w->work);
    if (st != napi_ok) {
        w->ok = false;
        w->error = "napi_create_async_work failed";
        napi_value result = MakeBool(env, false);
        napi_resolve_deferred(env, deferred, result);
        delete w;
        return promise;
    }
    napi_queue_async_work(env, w->work);
    return promise;
}

napi_value PairingStatus(napi_env env, napi_callback_info /*info*/) {
#ifdef LANSYNC_STUB
    return MakeString(env, "{}");
#else
    std::lock_guard<std::mutex> lock(g_mu);
    if (!g_client) {
        g_lastError = "client not initialized";
        return MakeString(env, "{}");
    }
    char *out = nullptr;
    int rc = lansync_client_pairing_status(g_client, &out);
    if (rc != 0) {
        g_lastError = takeCString(lansync_last_error());
        return MakeString(env, "{}");
    }
    std::string json = takeCString(out);
    if (json.empty()) {
        json = "{}";
    }
    return MakeString(env, json);
#endif
}

struct SyncWork {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    bool ok = false;
    std::string json = "{}";
    std::string error;
};

void SyncExecute(napi_env /*env*/, void *data) {
    auto *w = static_cast<SyncWork *>(data);
#ifdef LANSYNC_STUB
    w->ok = false;
    w->error = "LANSYNC_STUB";
#else
    LanSyncHandle *client = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mu);
        client = g_client;
    }
    if (!client) {
        w->ok = false;
        w->error = "client not initialized";
        return;
    }
    // 与 AddManual/Pair 互斥，防止并发 block_on 同一 runtime。
    std::lock_guard<std::mutex> opLock(g_clientOpMu);
    OH_LOG_INFO(LOG_APP, "syncOnce begin");
    int rc = lansync_client_connect(client);
    OH_LOG_INFO(LOG_APP, "syncOnce connect rc=%{public}d", rc);
    if (rc != 0) {
        w->ok = false;
        w->error = takeCString(lansync_last_error());
        if (w->error.empty()) {
            w->error = "connect failed rc=" + std::to_string(rc);
        }
        OH_LOG_ERROR(LOG_APP, "connect failed: %{public}s", w->error.c_str());
        return;
    }
    OH_LOG_INFO(LOG_APP, "syncOnce connected, pulling");
    char *out = nullptr;
    rc = lansync_client_sync_once(client, &out);
    if (rc != 0) {
        w->ok = false;
        w->error = takeCString(lansync_last_error());
        if (w->error.empty()) {
            w->error = "sync_once failed rc=" + std::to_string(rc);
        }
        OH_LOG_ERROR(LOG_APP, "syncOnce failed: %{public}s", w->error.c_str());
        return;
    }
    w->ok = true;
    w->json = takeCString(out);
    if (w->json.empty()) {
        w->json = "{}";
    }
    OH_LOG_INFO(LOG_APP, "syncOnce ok json=%{public}s", w->json.c_str());
#endif
}

void SyncComplete(napi_env env, napi_status /*status*/, void *data) {
    auto *w = static_cast<SyncWork *>(data);
    {
        std::lock_guard<std::mutex> lock(g_mu);
        g_lastError = w->ok ? std::string() : w->error;
    }
    napi_value result = MakeString(env, w->ok ? w->json : std::string("{}"));
    napi_resolve_deferred(env, w->deferred, result);
    napi_delete_async_work(env, w->work);
    delete w;
}

struct DownloadWork {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string fileId;
    bool ok = false;
    std::string json = "{}";
    std::string error;
};

void DownloadExecute(napi_env /*env*/, void *data) {
    auto *w = static_cast<DownloadWork *>(data);
#ifdef LANSYNC_STUB
    w->ok = false;
    w->error = "LANSYNC_STUB";
#else
    LanSyncHandle *client = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mu);
        client = g_client;
    }
    if (!client) {
        w->ok = false;
        w->error = "client not initialized";
        return;
    }
    if (w->fileId.empty()) {
        w->ok = false;
        w->error = "empty file_id";
        return;
    }
    std::lock_guard<std::mutex> opLock(g_clientOpMu);
    OH_LOG_INFO(LOG_APP, "downloadFile begin id=%{public}s", w->fileId.c_str());
    int rc = lansync_client_connect(client);
    if (rc != 0) {
        w->ok = false;
        w->error = takeCString(lansync_last_error());
        if (w->error.empty()) {
            w->error = "connect failed rc=" + std::to_string(rc);
        }
        return;
    }
    char *out = nullptr;
    rc = lansync_client_download_file(client, w->fileId.c_str(), &out);
    if (rc != 0) {
        w->ok = false;
        w->error = takeCString(lansync_last_error());
        if (w->error.empty()) {
            w->error = "download_file failed rc=" + std::to_string(rc);
        }
        OH_LOG_ERROR(LOG_APP, "downloadFile failed: %{public}s", w->error.c_str());
        return;
    }
    w->ok = true;
    w->json = takeCString(out);
    if (w->json.empty()) {
        w->json = "{}";
    }
    std::string path;
    if (g_fileState) {
        std::lock_guard<std::mutex> lock(g_fileState->mu);
        path = g_fileState->lastCompletedPath;
    }
    if (path.empty()) {
        w->ok = false;
        w->error = "download completed but local path empty (file_begin/filesRoot?)";
        OH_LOG_ERROR(LOG_APP, "downloadFile missing path id=%{public}s filesRoot=%{public}s",
                     w->fileId.c_str(),
                     g_fileState ? g_fileState->filesRoot.c_str() : "(null)");
        return;
    }
    // 把本地路径塞进摘要，方便 ArkTS 更新曲库
    if (w->json.size() >= 2 && w->json.back() == '}') {
        w->json.pop_back();
        if (w->json.back() != '{') {
            w->json.push_back(',');
        }
        w->json += "\"path\":\"";
        for (char c : path) {
            if (c == '\\' || c == '"') {
                w->json.push_back('\\');
            }
            w->json.push_back(c);
        }
        w->json += "\"}";
    }
    OH_LOG_INFO(LOG_APP, "downloadFile ok %{public}s", w->json.c_str());
#endif
}

void DownloadComplete(napi_env env, napi_status /*status*/, void *data) {
    auto *w = static_cast<DownloadWork *>(data);
    {
        std::lock_guard<std::mutex> lock(g_mu);
        g_lastError = w->ok ? std::string() : w->error;
    }
    napi_value result = MakeString(env, w->ok ? w->json : std::string("{}"));
    napi_resolve_deferred(env, w->deferred, result);
    napi_delete_async_work(env, w->work);
    delete w;
}

napi_value SyncOnce(napi_env env, napi_callback_info /*info*/) {
    napi_deferred deferred = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &deferred, &promise);

    auto *w = new SyncWork();
    w->deferred = deferred;
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "lanSyncOnce", NAPI_AUTO_LENGTH, &resourceName);
    napi_status st = napi_create_async_work(env, nullptr, resourceName, SyncExecute, SyncComplete, w, &w->work);
    if (st != napi_ok) {
        w->ok = false;
        w->error = "napi_create_async_work failed";
        {
            std::lock_guard<std::mutex> lock(g_mu);
            g_lastError = w->error;
        }
        napi_value result = MakeString(env, "{}");
        napi_resolve_deferred(env, deferred, result);
        delete w;
        return promise;
    }
    napi_queue_async_work(env, w->work);
    return promise;
}

napi_value DownloadFile(napi_env env, napi_callback_info info) {
    napi_deferred deferred = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &deferred, &promise);

    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto *w = new DownloadWork();
    w->deferred = deferred;
    if (argc >= 1) {
        readUtf8Arg(env, args[0], w->fileId);
    }
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "lanSyncDownloadFile", NAPI_AUTO_LENGTH, &resourceName);
    napi_status st =
        napi_create_async_work(env, nullptr, resourceName, DownloadExecute, DownloadComplete, w, &w->work);
    if (st != napi_ok) {
        w->ok = false;
        w->error = "napi_create_async_work failed";
        {
            std::lock_guard<std::mutex> lock(g_mu);
            g_lastError = w->error;
        }
        napi_value result = MakeString(env, "{}");
        napi_resolve_deferred(env, deferred, result);
        delete w;
        return promise;
    }
    napi_queue_async_work(env, w->work);
    return promise;
}

napi_value EnqueueChanges(napi_env env, napi_callback_info info) {
#ifdef LANSYNC_STUB
    (void)info;
    g_lastError = "LANSYNC_STUB";
    return MakeInt32(env, -1);
#else
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string json;
    if (argc < 1 || !readUtf8Arg(env, args[0], json) || json.empty()) {
        g_lastError = "changes_json required";
        return MakeInt32(env, -2);
    }
    LanSyncHandle *client = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mu);
        client = g_client;
    }
    if (!client) {
        g_lastError = "client not initialized";
        return MakeInt32(env, -1);
    }
    std::lock_guard<std::mutex> opLock(g_clientOpMu);
    int rc = lansync_client_enqueue_changes(client, json.c_str());
    if (rc < 0) {
        g_lastError = takeCString(lansync_last_error());
        OH_LOG_ERROR(LOG_APP, "enqueueChanges failed rc=%{public}d err=%{public}s", rc,
                     g_lastError.c_str());
        return MakeInt32(env, rc);
    }
    g_lastError.clear();
    OH_LOG_INFO(LOG_APP, "enqueueChanges ok count=%{public}d", rc);
    return MakeInt32(env, rc);
#endif
}

napi_value Unpair(napi_env env, napi_callback_info /*info*/) {
#ifdef LANSYNC_STUB
    return MakeBool(env, false);
#else
    std::lock_guard<std::mutex> lock(g_mu);
    if (!g_client) {
        g_lastError = "client not initialized";
        return MakeBool(env, false);
    }
    int rc = lansync_client_unpair(g_client);
    if (rc != 0) {
        g_lastError = takeCString(lansync_last_error());
        if (g_lastError.empty()) {
            g_lastError = "unpair failed";
        }
        return MakeBool(env, false);
    }
    g_lastError.clear();
    return MakeBool(env, true);
#endif
}

napi_value SetApplyHandler(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) {
        return MakeBool(env, false);
    }
    napi_valuetype vt = napi_undefined;
    napi_typeof(env, args[0], &vt);
    if (vt != napi_function) {
        return MakeBool(env, false);
    }
    if (g_applyTsfn) {
        napi_release_threadsafe_function(g_applyTsfn, napi_tsfn_abort);
        g_applyTsfn = nullptr;
    }
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "lanSyncApply", NAPI_AUTO_LENGTH, &resourceName);
    napi_status st = napi_create_threadsafe_function(
        env, args[0], nullptr, resourceName, 0, 1, nullptr, nullptr, nullptr, ApplyTsfnCallJs, &g_applyTsfn);
    if (st != napi_ok) {
        OH_LOG_ERROR(LOG_APP, "napi_create_threadsafe_function failed");
        g_applyTsfn = nullptr;
        return MakeBool(env, false);
    }
    OH_LOG_INFO(LOG_APP, "apply handler registered");
    return MakeBool(env, true);
}

napi_value CompleteApply(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int64_t id = 0;
    if (argc < 1 || napi_get_value_int64(env, args[0], &id) != napi_ok) {
        return MakeBool(env, false);
    }
    std::string result = "{\"status\":\"applied\"}";
    if (argc >= 2) {
        readUtf8Arg(env, args[1], result);
    }
    ApplyJob *job = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_applyMu);
        auto it = g_applyJobs.find((uint64_t)id);
        if (it != g_applyJobs.end()) {
            job = it->second;
        }
    }
    if (!job) {
        return MakeBool(env, false);
    }
    {
        std::lock_guard<std::mutex> lock(job->mu);
        job->result = result;
        job->done = true;
    }
    job->cv.notify_all();
    return MakeBool(env, true);
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"isReady", nullptr, IsReady, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"initClient", nullptr, InitClient, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"lastError", nullptr, LastError, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"discover", nullptr, Discover, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"addManual", nullptr, AddManual, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pair", nullptr, Pair, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"syncOnce", nullptr, SyncOnce, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"enqueueChanges", nullptr, EnqueueChanges, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"downloadFile", nullptr, DownloadFile, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pairingStatus", nullptr, PairingStatus, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"unpair", nullptr, Unpair, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setApplyHandler", nullptr, SetApplyHandler, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"completeApply", nullptr, CompleteApply, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

} // namespace

static napi_module g_lansyncModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "lansync",
    .nm_priv = ((void *)0),
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterLansyncModule(void) {
    napi_module_register(&g_lansyncModule);
}
