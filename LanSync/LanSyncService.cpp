#include "LanSyncService.h"

#include "lan_sync.h"

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

#include "Utils/Utils.h"
#include "Utils/rapidjson.h"

#include <cerrno>
#include <chrono>
#include <cstring>
#include <fstream>
#include <unordered_map>

namespace {

std::string takeCString(char *p) {
    if (!p) {
        return {};
    }
    std::string s(p);
    lansync_free(p);
    return s;
}

std::string takeLastError(const std::string &fallback) {
    std::string detail = takeCString(lansync_last_error());
    if (!detail.empty()) {
        return detail;
    }
    return fallback;
}

/** 探测本机端口是否在听，便于确认 rustls/HTTPS 是否真的起来。 */
bool probeLocalTcp(uint16_t port) {
#ifdef _WIN32
    SOCKET fd = ::socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd == INVALID_SOCKET) {
        return false;
    }
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    u_long nonblock = 1;
    ioctlsocket(fd, FIONBIO, &nonblock);
    int rc = ::connect(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr));
    bool ok = false;
    if (rc == 0) {
        ok = true;
    } else {
        int wsa = WSAGetLastError();
        if (wsa == WSAEWOULDBLOCK || wsa == WSAEINPROGRESS) {
            fd_set wfds;
            FD_ZERO(&wfds);
            FD_SET(fd, &wfds);
            timeval tv{0, 300000}; // 300ms
            if (select(0, nullptr, &wfds, nullptr, &tv) > 0) {
                int err = 0;
                int len = sizeof(err);
                if (getsockopt(fd, SOL_SOCKET, SO_ERROR, reinterpret_cast<char *>(&err), &len) == 0
                    && err == 0) {
                    ok = true;
                }
            }
        }
    }
    closesocket(fd);
    return ok;
#else
    int fd = ::socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        return false;
    }
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }
    int rc = ::connect(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr));
    bool ok = false;
    if (rc == 0) {
        ok = true;
    } else if (errno == EINPROGRESS) {
        fd_set wfds;
        FD_ZERO(&wfds);
        FD_SET(fd, &wfds);
        timeval tv{0, 300000}; // 300ms
        if (select(fd + 1, nullptr, &wfds, nullptr, &tv) > 0) {
            int err = 0;
            socklen_t len = sizeof(err);
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0 && err == 0) {
                ok = true;
            }
        }
    }
    ::close(fd);
    return ok;
#endif
}

} // namespace

LanSyncService &lanSyncService() {
    static LanSyncService inst;
    return inst;
}

LanSyncService::LanSyncService() = default;

LanSyncService::~LanSyncService() {
    stop();
}

bool LanSyncService::startServer(const std::string &dataDir, const std::string &displayName,
                                 const NodeCallbacks &callbacks) {
    stopServer();
    ERR_LOG2("LanSync startServer dataDir=%s name=%s", dataDir.c_str(), displayName.c_str());
    m_server = lansync_server_create(dataDir.c_str(), displayName.c_str(), callbacks);
    if (!m_server) {
        m_lastError = takeLastError("lansync_server_create failed");
        ERR_LOG1("LanSync server create failed: %s", m_lastError.c_str());
        return false;
    }
    int rc = lansync_server_start(m_server);
    if (rc != 0) {
        m_lastError = takeLastError("lansync_server_start rc=" + std::to_string(rc));
        ERR_LOG1("LanSync server start failed: %s", m_lastError.c_str());
        lansync_destroy(m_server);
        m_server = nullptr;
        return false;
    }
    m_lastError.clear();
    m_serverDataDir = dataDir;
    const bool listening = probeLocalTcp(18443);
    ERR_LOG1("LanSync server started (HTTPS + mDNS on :18443), listen_ok=%d", listening ? 1 : 0);
    if (!listening) {
        ERR_LOG0("LanSync WARNING: :18443 not accepting TCP — check rustls CryptoProvider / HTTPS serve logs");
    }
    return true;
}

bool LanSyncService::ensureClient(const std::string &dataDir, const std::string &displayName,
                                  const NodeCallbacks &callbacks) {
    if (m_client) {
        return true;
    }
    m_client = lansync_client_create(dataDir.c_str(), displayName.c_str(), "desktop", callbacks);
    if (!m_client) {
        m_lastError = "lansync_client_create failed";
        return false;
    }
    m_lastError.clear();
    return true;
}

void LanSyncService::stopServer() {
    if (!m_server) {
        return;
    }
    lansync_server_stop(m_server);
    lansync_destroy(m_server);
    m_server = nullptr;
    m_serverDataDir.clear();
}

void LanSyncService::stopClient() {
    if (!m_client) {
        return;
    }
    lansync_destroy(m_client);
    m_client = nullptr;
}

void LanSyncService::stop() {
    stopClient();
    stopServer();
}

bool LanSyncService::createPairing(std::string &outJson) {
    if (!m_server) {
        m_lastError = "server not running";
        return false;
    }
    char *out = nullptr;
    int rc = lansync_server_create_pairing(m_server, &out);
    if (rc != 0) {
        m_lastError = "create_pairing rc=" + std::to_string(rc);
        return false;
    }
    outJson = takeCString(out);
    return true;
}

bool LanSyncService::approvePairing() {
    if (!m_server) {
        m_lastError = "server not running";
        return false;
    }
    int rc = lansync_server_approve_pairing(m_server);
    if (rc != 0) {
        m_lastError = "approve_pairing rc=" + std::to_string(rc);
        return false;
    }
    return true;
}

bool LanSyncService::rejectPairing() {
    if (!m_server) {
        m_lastError = "server not running";
        return false;
    }
    int rc = lansync_server_reject_pairing(m_server);
    if (rc != 0) {
        m_lastError = "reject_pairing rc=" + std::to_string(rc);
        return false;
    }
    return true;
}

bool LanSyncService::cancelPairing() {
    if (!m_server) {
        m_lastError = "server not running";
        return false;
    }
    int rc = lansync_server_cancel_pairing(m_server);
    if (rc != 0) {
        m_lastError = takeLastError("cancel_pairing rc=" + std::to_string(rc));
        return false;
    }
    return true;
}

bool LanSyncService::serverPairingStatus(std::string &outJson) {
    if (!m_server) {
        m_lastError = "server not running";
        return false;
    }
    char *out = nullptr;
    int rc = lansync_server_pairing_status(m_server, &out);
    if (rc != 0) {
        m_lastError = takeLastError("pairing_status rc=" + std::to_string(rc));
        return false;
    }
    outJson = takeCString(out);
    return true;
}

bool LanSyncService::listDevices(std::string &outJson) {
    if (!m_server) {
        m_lastError = "server not running";
        return false;
    }
    char *out = nullptr;
    if (lansync_server_list_devices(m_server, &out) != 0) {
        m_lastError = "list_devices failed";
        return false;
    }
    outJson = takeCString(out);
    return true;
}

bool LanSyncService::revokeDevice(const std::string &deviceId, bool &found) {
    found = false;
    if (!m_server) {
        m_lastError = "server not running";
        return false;
    }
    if (deviceId.empty()) {
        m_lastError = "device_id required";
        return false;
    }
    int rc = lansync_server_revoke_device(m_server, deviceId.c_str());
    if (rc == 0) {
        found = true;
        return true;
    }
    if (rc == 1) {
        found = false;
        return true;
    }
    m_lastError = takeLastError("revoke_device rc=" + std::to_string(rc));
    return false;
}

namespace {

constexpr int64_t kHistoryRetainMs = 60LL * 24 * 3600 * 1000;
constexpr int64_t kOnlineWindowMs = 120LL * 1000;

int64_t nowMs() {
    return (int64_t)std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
}

std::string historyPath(const std::string &dataDir) {
    if (dataDir.empty()) {
        return {};
    }
    if (dataDir.back() == '/' || dataDir.back() == '\\') {
        return dataDir + "sync_history.json";
    }
    return dataDir + PATH_SEP_STR + "sync_history.json";
}

bool loadHistoryDoc(const std::string &path, rapidjson::Document &doc) {
    doc.SetObject();
    if (path.empty()) {
        return false;
    }
    FILE *fp = fopenUtf8(path.c_str(), "rb");
    if (!fp) {
        doc.AddMember("seen", rapidjson::Value(rapidjson::kObjectType), doc.GetAllocator());
        doc.AddMember("entries", rapidjson::Value(rapidjson::kArrayType), doc.GetAllocator());
        return true;
    }
    std::string raw;
    char buf[4096];
    size_t n = 0;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        raw.append(buf, n);
    }
    fclose(fp);
    if (doc.Parse(raw.c_str()).HasParseError() || !doc.IsObject()) {
        doc.SetObject();
    }
    auto &a = doc.GetAllocator();
    if (!doc.HasMember("seen") || !doc["seen"].IsObject()) {
        doc.RemoveMember("seen");
        doc.AddMember("seen", rapidjson::Value(rapidjson::kObjectType), a);
    }
    if (!doc.HasMember("entries") || !doc["entries"].IsArray()) {
        doc.RemoveMember("entries");
        doc.AddMember("entries", rapidjson::Value(rapidjson::kArrayType), a);
    }
    return true;
}

void saveHistoryDoc(const std::string &path, const rapidjson::Document &doc) {
    if (path.empty()) {
        return;
    }
    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    doc.Accept(w);
    FILE *fp = fopenUtf8(path.c_str(), "wb");
    if (!fp) {
        return;
    }
    fwrite(buf.GetString(), 1, buf.GetSize(), fp);
    fclose(fp);
}

const char *presenceOf(int64_t lastSeen, int64_t now, const char *status) {
    if (status && std::strcmp(status, "revoked") == 0) {
        return "revoked";
    }
    if (lastSeen > 0 && now - lastSeen <= kOnlineWindowMs) {
        return "online";
    }
    if (lastSeen > 0 && now - lastSeen <= 24LL * 3600 * 1000) {
        return "idle";
    }
    return "offline";
}

} // namespace

void LanSyncService::enrichDevicesAndHistory(std::string &devicesJson, int libraryTrackCount) {
    rapidjson::Document devices;
    if (devices.Parse(devicesJson.c_str()).HasParseError() || !devices.IsArray()) {
        return;
    }
    const int64_t now = nowMs();
    const std::string path = historyPath(m_serverDataDir);
    rapidjson::Document hist;
    loadHistoryDoc(path, hist);
    auto &ha = hist.GetAllocator();
    rapidjson::Value &seen = hist["seen"];
    rapidjson::Value &entries = hist["entries"];

    for (auto &d : devices.GetArray()) {
        if (!d.IsObject()) {
            continue;
        }
        std::string id;
        if (d.HasMember("device_id") && d["device_id"].IsString()) {
            id = d["device_id"].GetString();
        }
        int64_t lastSync = 0;
        if (d.HasMember("last_sync_at") && d["last_sync_at"].IsNumber()) {
            lastSync = d["last_sync_at"].GetInt64();
        }
        int64_t lastSeen = 0;
        if (d.HasMember("last_seen_at") && d["last_seen_at"].IsNumber()) {
            lastSeen = d["last_seen_at"].GetInt64();
        }
        int64_t pairedAt = 0;
        if (d.HasMember("paired_at") && d["paired_at"].IsNumber()) {
            pairedAt = d["paired_at"].GetInt64();
        }
        std::string name;
        if (d.HasMember("device_name") && d["device_name"].IsString()) {
            name = d["device_name"].GetString();
        }
        std::string dtype;
        if (d.HasMember("device_type") && d["device_type"].IsString()) {
            dtype = d["device_type"].GetString();
        }
        const char *st = "active";
        if (d.HasMember("status") && d["status"].IsString()) {
            st = d["status"].GetString();
        }

        int64_t prevSync = 0;
        bool known = false;
        if (!id.empty() && seen.HasMember(id.c_str()) && seen[id.c_str()].IsInt64()) {
            prevSync = seen[id.c_str()].GetInt64();
            known = true;
        }

        auto pushEntry = [&](const char *kind, int64_t at) {
            rapidjson::Value e(rapidjson::kObjectType);
            e.AddMember("device_id", rapidjson::Value(id.c_str(), ha), ha);
            e.AddMember("device_name", rapidjson::Value(name.c_str(), ha), ha);
            e.AddMember("device_type", rapidjson::Value(dtype.c_str(), ha), ha);
            e.AddMember("kind", rapidjson::Value(kind, ha), ha);
            e.AddMember("at", at, ha);
            e.AddMember("tracks", libraryTrackCount, ha);
            e.AddMember("last_sync_at", lastSync, ha);
            entries.PushBack(e, ha);
        };

        if (!id.empty() && !known && pairedAt > 0) {
            pushEntry("paired", pairedAt);
        }
        if (!id.empty() && lastSync > 0 && lastSync != prevSync) {
            pushEntry("sync", lastSync > 0 ? lastSync : now);
        }
        if (!id.empty()) {
            rapidjson::Value key(id.c_str(), ha);
            if (seen.HasMember(id.c_str())) {
                seen[id.c_str()] = lastSync;
            } else {
                seen.AddMember(key, lastSync, ha);
            }
        }

        d.AddMember("presence", rapidjson::Value(presenceOf(lastSeen, now, st), devices.GetAllocator()),
                    devices.GetAllocator());
        d.AddMember("library_tracks", libraryTrackCount, devices.GetAllocator());
    }

    // prune
    rapidjson::Value kept(rapidjson::kArrayType);
    const int64_t cutoff = now - kHistoryRetainMs;
    for (auto &e : entries.GetArray()) {
        if (e.IsObject() && e.HasMember("at") && e["at"].IsNumber() && e["at"].GetInt64() >= cutoff) {
            rapidjson::Value copy;
            copy.CopyFrom(e, ha);
            kept.PushBack(copy, ha);
        }
    }
    hist["entries"] = kept;
    saveHistoryDoc(path, hist);

    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    devices.Accept(w);
    devicesJson.assign(buf.GetString(), buf.GetSize());
}

std::string LanSyncService::syncHistoryJson(const std::string &deviceIdFilter) const {
    rapidjson::Document hist;
    loadHistoryDoc(historyPath(m_serverDataDir), hist);
    const int64_t cutoff = nowMs() - kHistoryRetainMs;
    rapidjson::Document out;
    out.SetObject();
    auto &a = out.GetAllocator();
    rapidjson::Value arr(rapidjson::kArrayType);
    if (hist.HasMember("entries") && hist["entries"].IsArray()) {
        for (auto &e : hist["entries"].GetArray()) {
            if (!e.IsObject() || !e.HasMember("at") || !e["at"].IsNumber()) {
                continue;
            }
            if (e["at"].GetInt64() < cutoff) {
                continue;
            }
            if (!deviceIdFilter.empty()) {
                if (!e.HasMember("device_id") || !e["device_id"].IsString()
                    || deviceIdFilter != e["device_id"].GetString()) {
                    continue;
                }
            }
            rapidjson::Value copy;
            copy.CopyFrom(e, a);
            arr.PushBack(copy, a);
        }
    }
    out.AddMember("entries", arr, a);
    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    out.Accept(w);
    return buf.GetString();
}

bool LanSyncService::discover(uint64_t timeoutMs, std::string &outJson) {
    if (!m_client) {
        m_lastError = "client not ready";
        return false;
    }
    ERR_LOG1("LanSync discover begin timeoutMs=%llu", (unsigned long long)timeoutMs);
    char *out = nullptr;
    int rc = lansync_client_discover(m_client, timeoutMs, &out);
    if (rc != 0) {
        m_lastError = takeLastError("discover rc=" + std::to_string(rc));
        ERR_LOG1("LanSync discover failed: %s", m_lastError.c_str());
        return false;
    }
    outJson = takeCString(out);
    ERR_LOG1("LanSync discover ok json=%s", outJson.c_str());
    return true;
}

bool LanSyncService::addManualServer(const std::string &host, uint16_t port, std::string &outJson) {
    if (!m_client) {
        m_lastError = "client not ready";
        return false;
    }
    char *out = nullptr;
    int rc = lansync_client_add_manual(m_client, host.c_str(), port, &out);
    if (rc != 0) {
        m_lastError = "add_manual rc=" + std::to_string(rc);
        return false;
    }
    outJson = takeCString(out);
    return true;
}

bool LanSyncService::pair(const std::string &serverId, const std::string &passcode) {
    if (!m_client) {
        m_lastError = "client not ready";
        return false;
    }
    int rc = lansync_client_pair(m_client, serverId.c_str(), passcode.c_str());
    if (rc != 0) {
        m_lastError = "pair rc=" + std::to_string(rc);
        return false;
    }
    return true;
}

bool LanSyncService::connectSession() {
    if (!m_client) {
        m_lastError = "client not ready";
        return false;
    }
    m_syncing = true;
    int rc = lansync_client_connect(m_client);
    if (rc != 0) {
        m_syncing = false;
        m_lastError = takeLastError("connect rc=" + std::to_string(rc));
        return false;
    }
    return true;
}

bool LanSyncService::syncOnce(std::string &outJson) {
    if (!m_client) {
        m_lastError = "client not ready";
        return false;
    }
    m_syncing = true;
    char *out = nullptr;
    int rc = lansync_client_sync_once(m_client, &out);
    m_syncing = false;
    if (rc != 0) {
        m_lastError = takeLastError("sync_once rc=" + std::to_string(rc));
        return false;
    }
    outJson = takeCString(out);
    m_lastSyncSummary = outJson.empty() ? "{}" : outJson;
    m_lastSyncAtMs = (int64_t)(std::chrono::duration_cast<std::chrono::milliseconds>(
                                   std::chrono::system_clock::now().time_since_epoch())
                                   .count());
    return true;
}

bool LanSyncService::pairingStatus(std::string &outJson) {
    if (!m_client) {
        m_lastError = "client not ready";
        return false;
    }
    char *out = nullptr;
    int rc = lansync_client_pairing_status(m_client, &out);
    if (rc != 0) {
        m_lastError = takeLastError("pairing_status rc=" + std::to_string(rc));
        return false;
    }
    outJson = takeCString(out);
    if (outJson.empty()) {
        outJson = "{}";
    }
    return true;
}

bool LanSyncService::unpair() {
    if (!m_client) {
        m_lastError = "client not ready";
        return false;
    }
    int rc = lansync_client_unpair(m_client);
    if (rc != 0) {
        m_lastError = "unpair rc=" + std::to_string(rc);
        return false;
    }
    m_lastSyncSummary.clear();
    m_lastSyncAtMs = 0;
    return true;
}

std::string LanSyncService::statusJson(const std::string &role) const {
    std::string err = m_lastError;
    // Escape minimal JSON
    for (size_t i = 0; i < err.size(); ++i) {
        if (err[i] == '"' || err[i] == '\\') {
            err.insert(i, "\\");
            ++i;
        }
    }
    std::string roleJson = "null";
    if (role == "server" || role == "client") {
        roleJson = std::string("\"") + role + "\"";
    }
    std::string lastSync = "null";
    if (!m_lastSyncSummary.empty()) {
        lastSync = std::string("{\"at\":") + std::to_string(m_lastSyncAtMs) + ",\"summary\":"
            + m_lastSyncSummary + "}";
    }
    return std::string("{\"available\":true,\"server_running\":")
        + (m_server ? "true" : "false")
        + ",\"client_ready\":"
        + (m_client ? "true" : "false")
        + ",\"role\":" + roleJson
        + ",\"syncing\":"
        + (m_syncing ? "true" : "false")
        + ",\"last_sync\":" + lastSync
        + ",\"last_error\":\"" + err + "\"}";
}
