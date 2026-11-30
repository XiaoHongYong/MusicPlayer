#pragma once

#include "lan_sync.h"

#include <cstdint>
#include <string>

/**
 * 桌面端 LAN Sync：服务器与客户端可同时存在。
 * 服务器给手机配对；客户端可加入另一台电脑的同步服务。
 */
class LanSyncService {
public:
    using NodeCallbacks = HostNodeCallbacks;

    LanSyncService();
    ~LanSyncService();

    LanSyncService(const LanSyncService &) = delete;
    LanSyncService &operator=(const LanSyncService &) = delete;

    /** 启动本机同步服务器（HTTPS + mDNS）。 */
    bool startServer(const std::string &dataDir, const std::string &displayName,
                     const NodeCallbacks &callbacks);

    /**
     * 确保客户端句柄已创建（不停止服务器）。
     * dataDir 建议与服务器目录分开，例如 .../lan-sync-client/。
     */
    bool ensureClient(const std::string &dataDir, const std::string &displayName,
                      const NodeCallbacks &callbacks);

    void stopServer();
    void stopClient();
    void stop();

    bool isServerRunning() const { return m_server != nullptr; }
    bool isClientReady() const { return m_client != nullptr; }

    // ---- 服务器 ----
    bool createPairing(std::string &outJson);
    bool approvePairing();
    bool rejectPairing();
    bool cancelPairing();
    /** 管理端配对状态：idle/pending/pending_approval + 客户端信息。 */
    bool serverPairingStatus(std::string &outJson);
    bool listDevices(std::string &outJson);
    /** 从服务器删除已配对设备；found=false 表示不存在。 */
    bool revokeDevice(const std::string &deviceId, bool &found);
    /**
     * 根据设备 last_sync_at 变化写入 60 天历史，并给设备 JSON 补 presence。
     * `devicesJson` 为 DeviceRecord 数组字符串，原地替换为增强后的数组。
     */
    void enrichDevicesAndHistory(std::string &devicesJson, int libraryTrackCount);
    /** 某设备（或全部）60 天内同步摘要 JSON：{"entries":[...]} */
    std::string syncHistoryJson(const std::string &deviceIdFilter) const;

    // ---- 客户端 ----
    bool discover(uint64_t timeoutMs, std::string &outJson);
    bool addManualServer(const std::string &host, uint16_t port, std::string &outJson);
    bool pair(const std::string &serverId, const std::string &passcode);
    bool connectSession();
    bool syncOnce(std::string &outJson);
    bool pairingStatus(std::string &outJson);
    bool unpair();

    bool isSyncing() const { return m_syncing; }
    std::string lastSyncSummary() const { return m_lastSyncSummary; }

    std::string lastError() const { return m_lastError; }

    /** JSON：available / server_running / client_ready / role / last_error / syncing / pairing / last_sync */
    std::string statusJson(const std::string &role = {}) const;

private:
    LanSyncHandle *m_server = nullptr;
    LanSyncHandle *m_client = nullptr;
    std::string m_serverDataDir;
    std::string m_lastError;
    bool m_syncing = false;
    std::string m_lastSyncSummary;
    int64_t m_lastSyncAtMs = 0;
};

LanSyncService &lanSyncService();
