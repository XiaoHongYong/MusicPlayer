# LAN Sync Protocol 规范

**版本**：1.0  
**状态**：已确定，作为实现依据  
**适用范围**：桌面端、移动端和 NAS 在局域网内的设备发现、配对、加密通信、设备管理和通用数据同步。

## 1. 概述

LAN Sync Protocol（以下简称“协议”）定义一套与业务数据无关的同步机制。同步引擎只处理 Collection、Change、Snapshot 和 Cursor；音乐播放器、思维导图、阅读器等应用通过第 1.6 节的四组接口提供业务数据、文件数据和冲突处理。

### 1.1 已确定的设计决策

| 项目 | 结论 |
| --- | --- |
| 服务器数量 | 一个客户端同一时间只与一个服务器配对。客户端只保存一个服务器的配对记录。 |
| 多服务器 | 不支持。客户端发现多个服务器时，只使用已配对的那一个；未配对时由用户选择一个完成配对。更换服务器必须先解除现有配对。 |
| 服务器并发 | 一台服务器同时服务多个客户端。每台客户端有独立的设备记录、公钥和会话。 |
| 同步方向 | 双向同步。服务器和客户端都可以产生变更，接收端业务决定是否应用。 |
| 节点接口 | 服务器和客户端都实现 `ContentProvider`、`ContentReceiver`、`FileProvider`、`FileReceiver`。 |
| 数据归属 | 两端各自拥有业务数据库。同步服务只维护变更日志、快照、游标、Outbox 等同步状态，通过接口访问业务数据和文件。 |
| 冲突处理 | 同步层不内置冲突策略，不按 Collection 模式强制服务器优先或最后写入优先。接收端业务通过 `ContentReceiver` 返回 `applied`、`merged`、`rejected` 或 `conflict`。 |
| 网络范围 | v1 只支持局域网直连。发现方式为 mDNS，手动输入 IP 和端口作为备用。认证、加密和同步层不依赖 mDNS。 |
| 实时通知 | v1 不实现 WebSocket。客户端按调度轮询。 |
| 配对方式 | 验证码只显示在服务器本机界面上。双方执行 SPAKE2 密钥交换，验证码不经过网络传输。 |
| 设备密钥 | 每台客户端生成独立的 Ed25519 身份密钥。服务器只保存已配对设备的公钥。系统中不存在全局 AES Key，也不保存长期共享对称密钥。 |
| 数据加密 | 每次会话用临时 X25519 协商密钥，再通过 HKDF-SHA256 派生 AES-256-GCM 会话密钥。 |
| 管理入口 | 设备列表、重命名、断开连接、撤销授权、生成验证码只在服务器本机界面和命令行提供。服务器不通过网络暴露管理 API。 |
| 文件传输 | 两端都实现 `FileProvider` 和 `FileReceiver`；二进制分块，每块独立 AES-256-GCM 加密，支持断点续传和分块校验。 |
| 密码学实现 | 只使用经过审查的标准密码库。禁止自行实现 SPAKE2、椭圆曲线、HKDF、AES-GCM 或随机数生成。 |

### 1.2 系统角色

| 角色 | 运行位置 | 职责 |
| --- | --- | --- |
| Sync Server | 桌面端或 NAS | mDNS 广播、配对、设备注册、会话管理、同步 API、变更日志、快照、文件传输协调、本机管理界面；服务器业务实现四组接口 |
| Sync Client | HarmonyOS 等客户端平台 | mDNS 发现、配对、会话认证、加解密、增量同步、文件传输、Outbox、同步调度；客户端业务实现四组接口 |
| 业务实现（两端） | 服务器和客户端进程内 | 实现 `ContentProvider`、`ContentReceiver`、`FileProvider`、`FileReceiver`，负责业务数据读写和冲突判断 |

业务实现不是独立部署组件，而是各端业务代码实现的一组接口。服务器和客户端使用同一套接口约定，同步引擎不依赖具体业务表结构。

### 1.3 协议组成

| 子协议 | 版本 | 职责 |
| --- | --- | --- |
| Discovery Protocol | 1.0 | mDNS 服务广播和客户端发现 |
| Pairing Protocol | 1.0 | 验证码、SPAKE2 密钥交换、设备加入确认 |
| Device Auth Protocol | 1.0 | 设备身份签名、会话建立、会话密钥派生 |
| Crypto Envelope | 1.0 | AES-256-GCM 消息封装、AAD、序号和防重放 |
| Node Interface | 1.0 | ContentProvider、ContentReceiver、FileProvider、FileReceiver |
| Sync Protocol | 1.0 | Collection、Change、Snapshot、Cursor、ACK、内容交付 |
| File Transfer Protocol | 1.0 | 文件元数据、分块加密、断点续传、完整性校验 |

发现、身份认证、数据加密、同步机制四个部分互相独立。mDNS 只负责找到服务器；设备身份和会话负责认证；Envelope 负责加密；同步协议只处理 Change。更换发现方式或增加远程连接时，后三层不需要修改。

### 1.4 总体流程

```mermaid
flowchart TD
    A[服务器启动] --> B[加载或生成服务器身份]
    B --> C[启动 HTTPS 服务]
    C --> D[注册 mDNS 服务]
    D --> E[等待客户端连接]

    E --> F[客户端发现服务器]
    F --> G{已有配对记录}
    G -- 否 --> H[用户选择服务器并输入验证码]
    H --> I[完成配对并保存指纹]
    G -- 是 --> J[校验 server_id 与指纹]
    I --> K[建立加密会话]
    J --> K
    K --> L[读取同步状态]
    L --> M{需要快照}
    M -- 是 --> N[拉取全量快照]
    M -- 否 --> O[跳过快照]
    N --> P[上传本地 Outbox]
    O --> P
    P --> Q[拉取增量变更]
    Q --> R[应用变更并更新游标]
    R --> S[发送 ACK]
    S --> T[等待下一次调度]
    T --> L
```

图中以客户端首次同步为例。服务器和客户端的同步引擎使用同一组内容接口：服务器通过自己的 `ContentProvider` 生成快照，通过自己的 `ContentReceiver` 接收客户端变更；客户端通过自己的 `ContentReceiver` 应用服务器内容。文件传输同样由两端的 `FileProvider` 和 `FileReceiver` 完成。

### 1.5 术语

| 术语 | 含义 |
| --- | --- |
| Collection | 一组业务实体的名称，例如 `music_favorites`。同步引擎不关心实体字段。 |
| Change | 对某个 Collection 中一个实体的新增、修改或删除记录。 |
| Snapshot | 某一时刻全部在线实体的只读副本，用于首次同步。 |
| Cursor | 节点已应用到的变更序号。 |
| Session | 一次设备认证后建立的加密通信上下文。 |
| Transfer | 一次文件上传或下载任务，包含若干加密分块。 |
| ContentProvider | 业务向同步引擎提供 Collection 列表和快照内容。 |
| ContentReceiver | 业务接收快照和变更，返回应用、合并、拒绝或冲突结果。 |
| FileProvider | 业务向文件传输提供文件元数据和分块数据。 |
| FileReceiver | 业务接收文件分块并提交或放弃文件。 |

### 1.6 节点接口

服务器和客户端是对称节点。每个节点包含一个同步引擎和一组业务实现。同步引擎不直接访问业务表，只通过以下接口读写业务内容。这些接口是节点内部接口，不通过网络暴露；网络接口只在两个同步引擎之间传输 Change、Snapshot 和文件分块。

#### 1.6.1 ContentProvider

```text
interface ContentProvider {
  collections(): CollectionSpec[]
  readSnapshot(tx, collection, cursor, limit): SnapshotPage
}

CollectionSpec = { name, schema_version }
SnapshotPage = { items: Entity[], next_cursor, done }
Entity = { collection, entity_id, payload, updated_at }
```

- `tx` 是节点本地数据库事务句柄。
- `readSnapshot` 必须在 `tx` 的隔离级别下读取业务数据，保证与 `snapshot_sequence` 对应。
- 同步引擎不解释 `payload`。
- v1 的首次快照由服务器 `ContentProvider` 生成并下发给客户端。客户端 `ContentProvider` 用于本地重建和后续反向同步；v1 服务器不主动请求客户端快照。

#### 1.6.2 ContentReceiver

```text
interface ContentReceiver {
  applySnapshot(tx, items, context): SnapshotApplyResult
  applyChanges(tx, changes, context): ChangeApplyResult
}

Context = {
  source: "push" | "pull" | "snapshot",
  snapshot_sequence?: integer
}

SnapshotApplyResult =
  | { status: "applied" }
  | { status: "rejected", code, message }
  | { status: "conflict", code, message }

ChangeApplyResult = {
  results: [
    | { operation_id, status: "applied" }
    | { operation_id, status: "merged", payload }
    | { operation_id, status: "rejected", code, message }
    | { operation_id, status: "conflict", code, message, current }
  ]
}
```

- `applySnapshot` 返回单个结果：`applied`、`rejected` 或 `conflict`。
- 同步引擎在调用 `applyChanges` 前，把 `origin_id` 填入每个 Change。服务器处理客户端推送时，`origin_id` 为发起设备；客户端拉取时，`origin_id` 为 Change 的原值。
- `context.source` 区分 `push`、`pull` 和 `snapshot`；快照时 `context.snapshot_sequence` 为快照对应的服务器序号。
- 业务在 `applyChanges` 内完成冲突判断和合并；同步引擎不比较版本，不选择胜者。
- `merged` 表示业务生成了新的 payload。服务器把 merged payload 作为新的 Change 写入日志，新 Change 使用服务器生成的 `operation_id`，`origin_id` 为 `server:<server_id>`。
- `conflict` 表示业务要求对方或用户先解决；该 Change 不写入日志。
- `rejected` 表示业务拒绝；不写入日志。
- 结果数组必须与输入 changes 顺序一致。接收端可以部分应用；同步引擎按每个结果推进。

#### 1.6.3 FileProvider / FileReceiver

```text
interface FileProvider {
  stat(file_id): FileStat
  readChunk(file_id, chunk_index): bytes
}

interface FileReceiver {
  begin(meta): void
  writeChunk(file_id, chunk_index, data): void
  complete(file_id, sha256): void
  abort(file_id): void
}

FileStat = { file_id, size, sha256, chunk_size, total_chunks }
```

- 两端都实现 `FileProvider` 和 `FileReceiver`。
- 上传：发送端 `FileProvider` 提供分块，接收端 `FileReceiver` 落盘。
- 下载：提供端 `FileProvider` 提供分块，接收端 `FileReceiver` 落盘。
- 分块加密、断点续传、哈希校验由文件传输层负责；接口只处理明文分块和元数据。

#### 1.6.4 本地写入接口

```text
interface SyncEngine {
  submitLocalChange(tx, change): void
}
```

- 两端业务在本地事务中写入业务数据后，调用 `submitLocalChange(tx, change)`。
- 同步引擎填入 `origin_id`：客户端为 `device:<device_id>`，服务器为 `server:<server_id>`。
- 客户端把 Change 写入 Outbox；服务器直接分配 `server_sequence` 并写入变更日志。
- 业务数据、Outbox、变更日志和游标必须使用同一个本地数据库事务句柄 `tx`。
- 如果业务数据库与同步状态表不在同一个事务能力范围内，本协议无法保证原子性；实现必须把同步状态表放在同一数据库或同一事务管理器中。

#### 1.6.5 数据归属

| 数据 | 归属 | 读写方 |
| --- | --- | --- |
| 业务实体 | 各端业务 | 业务实现；同步引擎通过 `ContentProvider` 和 `ContentReceiver` |
| 变更日志、快照表、游标、Outbox、幂等表 | 同步引擎 | 同步引擎直接读写 |
| 文件内容 | 各端业务 | 业务实现；文件传输层通过 `FileProvider` 和 `FileReceiver` |
| 设备私钥、服务器指纹 | 同步引擎安全存储 | 同步引擎 |

同步引擎不执行任何业务 SQL，也不维护业务实体的当前状态副本。变更日志和快照中的 payload 是同步数据，不是业务主数据。

## 2. 服务发现

### 2.1 mDNS 广播

服务器启动后注册以下服务：

| 项目 | 值 |
| --- | --- |
| 服务类型 | `_lansync._tcp.local.` |
| 实例名 | `<server_name>._lansync._tcp.local.` |
| 主机名 | 服务器的本地主机名，例如 `desktop.local` |
| 端口 | `18443` |
| 传输协议 | TCP |

实例名冲突时，服务器在名称后追加 ` (2)`、` (3)`，直到注册成功。

TXT Record 字段：

| 键 | 示例 | 说明 |
| --- | --- | --- |
| `v` | `1` | 协议主版本 |
| `sid` | `9f2c4a...` | `server_id`，32 位十六进制 |
| `product` | `RiverSync` | 产品标识 |
| `caps` | `sync,file` | 支持的能力 |
| `fp` | `ab12...` | 服务器身份公钥的 SHA-256，64 位十六进制 |
| `tfp` | `cd34...` | TLS 证书的 SHA-256，64 位十六进制 |

TXT Record 示例：

```text
v=1
sid=9f2c4a7d1e8b3c5f6a0d2e4b7c9f1a3d
product=RiverSync
caps=sync,file
fp=ab12cd34ef56...
tfp=cd34ef56ab12...
```

TXT Record 必须满足以下约束：

- 只使用 ASCII 字符。
- 每个 `key=value` 不超过 255 字节，整个 TXT Record 不超过 1300 字节。
- 不广播密钥、验证码、访问 Token、用户身份、文件路径或服务器私有信息。

mDNS 数据可能被局域网内其他设备观察和伪造，因此广播内容只作为发现线索，不能作为信任依据。

### 2.2 客户端发现策略

客户端实现常驻的 `SyncDiscoveryService`，行为如下：

| 触发条件 | 行为 |
| --- | --- |
| 应用启动 | 立即开始浏览 |
| 网络连接成功 | 取消旧浏览，重新开始 |
| Wi-Fi 网络变化 | 取消旧浏览，重新开始 |
| 定时刷新 | 每 45 秒重新浏览一次 |
| 服务器消失 | 标记为离线，暂停同步调度 |
| 应用进入后台 | 停止定时浏览 |
| 应用回到前台 | 立即浏览 |
| 用户手动刷新 | 立即浏览 |

已配对客户端的过滤规则：

1. 只接受 `sid` 等于本地配对记录中 `server_id` 的广播，其他广播直接忽略。
2. 比较 TXT `fp` 与本地保存的服务器身份公钥指纹。不一致时进入 `identity_changed` 状态，不建立连接，提示用户重新配对。
3. 比较 TXT `tfp` 与本地保存的 TLS 证书指纹。不一致时进入 `tls_identity_changed` 状态，不建立连接，提示用户重新配对。
4. 解析全部 A/AAAA 地址，优先尝试 IPv4，间隔 200 毫秒并行尝试 IPv6。对每个地址调用 `GET /api/v1/server/health`，第一个成功的地址作为当前连接地址。
5. 连续 3 次健康检查失败后标记服务器离线。重试间隔为 5、10、20、30、60 秒，最长 60 秒。

未配对客户端的行为：

- 展示所有 `product` 和 `caps` 匹配的服务器候选。
- 用户选择一个服务器后进入配对流程。
- 配对成功后只保留该服务器的配对记录。

mDNS 结果不代表服务器在线。在线状态以健康检查结果为准。

### 2.3 公开接口

`GET /api/v1/server/info` 不需要认证，返回：

```json
{
  "protocol_version": 1,
  "server_id": "9f2c4a7d1e8b3c5f6a0d2e4b7c9f1a3d",
  "server_name": "My Desktop",
  "product": "RiverSync",
  "public_key": "base64url...",
  "public_key_fingerprint": "ab12cd34...",
  "tls_certificate_sha256": "cd34ef56...",
  "capabilities": [
    "sync.snapshot",
    "sync.incremental",
    "sync.bidirectional",
    "file.upload",
    "file.download"
  ]
}
```

`GET /api/v1/server/health` 返回：

```json
{
  "status": "ok",
  "protocol_version": 1,
  "server_time": 1795830000000
}
```

两个接口只返回公开信息。客户端在未配对阶段不通过这两个接口发送任何密钥或设备信息。未配对客户端接受服务器自签名证书，只读取公开信息；配对批准后保存并固定证书指纹，之后所有连接必须校验证书指纹。

### 2.4 服务器身份

服务器首次启动时生成并保存以下材料：

| 材料 | 要求 |
| --- | --- |
| `server_id` | 128 位随机数，32 位十六进制 |
| 身份签名密钥 | Ed25519 长期密钥对 |
| TLS 证书密钥 | P-256 ECDSA 长期密钥对 |
| TLS 证书 | 自签名，有效期 10 年，包含 `server_id` 和 `server_name` |

服务器身份公钥指纹为公钥的 SHA-256，TLS 证书指纹为证书 DER 编码的 SHA-256。

保存规则：

- 身份私钥和 TLS 私钥必须保存在操作系统安全存储中，不能写入普通配置文件。
- 服务器每次启动加载已有身份，不重新生成。
- 服务器备份必须包含身份密钥和 TLS 密钥。丢失后所有客户端必须重新配对。
- `server_id` 不变但身份公钥指纹变化时，客户端必须阻止连接。
- `server_id` 变化时视为新服务器，客户端必须重新配对。
- TLS 证书轮换等同于服务器身份变更，客户端必须重新配对。

手动连接时，用户输入 `host:port`。客户端先调用 `/server/info`，再按上述规则比较 `server_id`、身份公钥指纹和 TLS 证书指纹。

## 3. 设备配对

### 3.1 配对前提

- 同一时间服务器只允许一个未完成的配对会话。
- 创建新会话会使旧会话失效。
- 验证码由服务器本机界面生成并显示，客户端用户手动输入。
- 服务器本机配对界面显示 `server_id` 的后 8 位和身份公钥指纹的前 8 位；客户端在输入验证码前显示所选服务器的相同字段。用户必须确认两边一致。
- 客户端在配对时为本次配对生成新的 `device_id` 和 Ed25519 身份密钥对。重新配对不复用旧身份。

### 3.2 配对流程

```mermaid
sequenceDiagram
    autonumber
    participant U as 用户
    participant C as 客户端
    participant S as 服务器
    participant UI as 服务器本机界面

    U->>UI: 点击“添加设备”
    UI->>S: 创建配对会话
    S->>S: 生成 6 位验证码，初始化 SPAKE2
    S-->>UI: 显示验证码（只显示在本机）
    U->>C: 输入验证码
    C->>S: POST /pairing/join（客户端 SPAKE2 消息）
    S-->>C: pairing_id、服务端 SPAKE2 消息
    C->>C: 计算共享密钥和确认密钥
    C->>S: POST /pairing/confirm（确认 MAC、设备信息）
    S->>S: 验证 MAC，确认客户端知道验证码
    S-->>UI: 显示待加入设备（名称、类型、IP）
    U->>UI: 允许加入
    loop 每 1 秒，最多 120 秒
        C->>S: GET /pairing/status
        alt 尚未批准
            S-->>C: pending_approval
        else 已批准
            S-->>C: approved、服务端确认 MAC、服务器信息
        end
    end
    C->>C: 验证 MAC、server_id 和当前 TLS 证书指纹
    C->>S: POST /pairing/complete
    S->>S: 写入设备记录，状态 active
    S-->>C: completed
    C->>C: 写入本地配对记录
```

### 3.3 配对状态机

```mermaid
stateDiagram-v2
    state "已创建" as created
    state "已交换" as exchanged
    state "已验证" as verified
    state "已批准" as approved
    state "已完成" as completed
    state "已拒绝" as rejected
    state "已过期" as expired
    state "已取消" as cancelled

    [*] --> created: 服务器创建会话
    created --> exchanged: 收到 join
    exchanged --> verified: 收到 confirm 且 MAC 正确
    verified --> approved: 本机用户允许
    verified --> rejected: 本机用户拒绝
    approved --> completed: 收到 complete
    created --> expired: 超时
    exchanged --> expired: 超时
    verified --> expired: 超时
    approved --> expired: 超时
    created --> cancelled: 取消
    exchanged --> cancelled: 取消
    verified --> cancelled: 取消
    approved --> cancelled: 取消
    rejected --> [*]
    expired --> [*]
    cancelled --> [*]
    completed --> [*]
```

时间限制：

| 阶段 | 限制 |
| --- | --- |
| 创建后等待 `join` | 120 秒 |
| `join` 后等待 `confirm` | 60 秒，且总时间不超过创建后 120 秒 |
| `verified` 后等待用户批准 | 120 秒 |
| 整个配对会话 | 最长 5 分钟 |

超时后会话进入 `expired`，客户端必须重新生成验证码。`completed` 状态保留 5 分钟，用于 `complete` 的幂等重试；之后删除配对会话。

客户端收到 `approved` 后必须执行以下校验：

- `metadata.server_id` 与配对前选择的 `server_id` 相同。
- `protocol_version` 在客户端支持的版本范围内。
- `key_fingerprint` 等于 `public_key` 的 SHA-256。
- `tls_certificate_sha256` 等于当前 TLS 连接证书的 SHA-256。

任一校验失败时中止配对，不保存任何凭据。

### 3.4 SPAKE2 密钥交换

配对采用 SPAKE2 对称 PAKE（RFC 9382），不使用 SPAKE2+。验证码由服务器生成、双方同时知道，不需要服务器预先保存 verifier；SPAKE2+ 的非对称形式在这里没有额外收益。

参数：

| 项目 | 值 |
| --- | --- |
| 协议 | SPAKE2，RFC 9382 |
| 群 | P-256 |
| 哈希 | SHA-256 |
| 身份 `idProver` | ASCII `lansync-client` |
| 身份 `idVerifier` | ASCII `lansync-server:` + `server_id` |
| 密码 | 6 位验证码的 ASCII 字节，不含空格 |
| 密钥确认 | 双向，必须执行 |

共享密钥和确认密钥的派生：

```text
T_pair = SHA-256(
    "LAN-SYNC-PAIR/1" ||
    0x00 ||
    lp(pairing_id) ||
    lp(client_share) ||
    lp(server_share)
)

PRK = HKDF-Extract(salt = T_pair, IKM = Z)

confirm_c2s = HKDF-Expand(PRK, "lansync/v1/pair/confirm-c2s", 32)
confirm_s2c = HKDF-Expand(PRK, "lansync/v1/pair/confirm-s2c", 32)

mac_c2s = HMAC-SHA256(
    confirm_c2s,
    "client-confirm" || T_pair || metadata_bytes
)

mac_s2c = HMAC-SHA256(
    confirm_s2c,
    "server-confirm" || T_pair || metadata_bytes
)
```

其中：

- `lp(x)` 表示 2 字节大端长度前缀加原始字节。
- `client_share` 和 `server_share` 是解码后的 SPAKE2 消息字节。
- `metadata_bytes` 是请求或响应中 `metadata` 字段解码后的原始 JSON 字节，最大 4 KiB。MAC 直接覆盖这些字节，服务器不得重新序列化 JSON。
- `Z` 是 SPAKE2 输出的共享密钥。

配对完成后，双方立即清除 `Z`、`confirm_c2s`、`confirm_s2c` 和验证码。配对阶段产生的密钥不用于后续通信，也不保存。

验证码不能直接作为 AES Key，也不能用 `SHA256(验证码)` 派生长期密钥。6 位验证码只有 100 万种取值，离线穷举无法通过哈希消除。

### 3.5 验证码规则

- 6 位十进制数字，允许前导零，使用操作系统 CSPRNG 在 `000000` 到 `999999` 之间均匀生成。
- 有效期 120 秒，从服务器创建会话时开始计算。
- 只能成功使用一次。
- 单个会话最多允许 5 次 `confirm` 失败。达到 5 次后会话立即失效，必须重新生成验证码。
- 验证码只显示在服务器本机界面，不写入网络请求、日志、分析事件或崩溃报告。
- 服务器同一时间只保存一个未完成配对会话。
- `join` 每个 IP 每分钟最多 10 次。
- `confirm` 每个会话最多 5 次。
- `status` 每个 `pairing_id` 每秒最多 2 次。
- 任一限制触发时返回 `429 rate_limited`。

### 3.6 配对数据

服务器保存的设备记录：

```json
{
  "device_id": "8a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "device_name": "Harmony Phone",
  "device_type": "harmonyos",
  "public_key": "base64url...",
  "key_id": "dk-3f2a1b4c5d6e7f80",
  "paired_at": 1795830000000,
  "last_seen_at": 1795830000000,
  "last_sync_at": 1795830000000,
  "status": "active"
}
```

客户端保存的配对记录：

```json
{
  "server_id": "9f2c4a7d1e8b3c5f6a0d2e4b7c9f1a3d",
  "server_name": "My Desktop",
  "server_public_key": "base64url...",
  "server_key_fingerprint": "ab12cd34...",
  "tls_certificate_sha256": "cd34ef56...",
  "device_id": "8a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "key_id": "dk-3f2a1b4c5d6e7f80",
  "paired_at": 1795830000000,
  "protocol_version": 1
}
```

`key_id` 等于 `dk-` 加设备身份公钥 SHA-256 的前 16 位十六进制字符。服务器在写入设备记录前校验 `key_id` 与设备公钥一致，并拒绝与现有 `active` 记录重复的 `device_id`。

客户端不保存验证码、SPAKE2 共享密钥或服务器签发的会话密钥。设备身份私钥保存在 HarmonyOS HUKS、系统 Keychain 或同等安全存储中。

### 3.7 解除配对、撤销与重新配对

客户端主动解除配对：

1. 已建立会话时调用 `POST /api/v1/device/unpair`。
2. 服务器把设备记录状态改为 `revoked`，关闭该设备的全部会话，保留记录用于审计。
3. 客户端删除配对记录、服务器公钥、TLS 证书指纹、同步游标和设备身份私钥。
4. 本地业务数据保留，不随解绑删除。
5. Outbox 保留。重新配对后，客户端为 Outbox 中的每条变更生成新的 `operation_id`，并按第 7.5 节重排。

服务器不可达时，客户端支持本地解除配对，立即删除本地凭据。服务器上的设备记录保留，需管理员在服务器本机撤销。

服务器管理员撤销设备：

- 设备记录状态改为 `revoked`。
- 服务器立即关闭该设备的全部会话。
- 设备后续请求返回 `403 device_revoked`。
- 客户端收到该错误后停止同步，删除本地配对记录和设备身份私钥，保留业务数据，并提示用户。

重新配对：

- 客户端生成新的 `device_id` 和新的 Ed25519 身份密钥。
- 服务器创建新的设备记录，旧记录保持 `revoked`。
- 旧记录在 90 天后删除。

服务器身份公钥或 TLS 证书指纹变化时，客户端阻止连接并要求重新配对。客户端不得自动接受新指纹。

## 4. 设备身份与会话

### 4.1 密钥用途

| 密钥 | 算法 | 生命周期 | 用途 |
| --- | --- | --- | --- |
| 服务器身份密钥 | Ed25519 | 长期 | 对会话建立消息签名 |
| 服务器 TLS 密钥 | P-256 ECDSA | 长期 | TLS 1.3 证书 |
| 客户端设备身份密钥 | Ed25519 | 长期，随设备记录 | 对会话建立消息签名 |
| 会话临时密钥 | X25519 | 每次会话 | 协商会话密钥 |
| 会话加密密钥 | AES-256-GCM | 每次会话 | 加密请求和响应 |

协议不保存长期共享对称密钥，也不存在全局 AES Key。服务器只保存客户端公钥；客户端只保存服务器公钥和 TLS 证书指纹。撤销设备只需停用对应公钥记录。

### 4.2 会话建立

```mermaid
sequenceDiagram
    autonumber
    participant C as 客户端
    participant S as 服务器

    C->>C: 生成临时 X25519 密钥对和 32 字节 nonce
    C->>S: POST /device/auth
    S->>S: 检查 device_id 和 key_id，确认状态为 active
    S->>S: 生成 session_id、临时 X25519 密钥对和 32 字节 nonce
    S-->>C: session_id、server_ephemeral、server_nonce、server_signature
    C->>C: 用固定服务器公钥验证 server_signature
    C->>C: 计算 X25519 共享密钥和会话密钥
    C->>S: POST /device/auth/confirm（client_signature、MAC）
    S->>S: 用设备公钥验证签名，验证 MAC
    S-->>C: 服务端确认 MAC
    C->>C: 验证 MAC，会话建立
```

签名原文：

```text
T = "LAN-SYNC-AUTH/1" ||
    0x00 ||
    lp(server_id) ||
    lp(device_id) ||
    lp(key_id) ||
    lp(session_id) ||
    client_ephemeral ||
    server_ephemeral ||
    client_nonce ||
    server_nonce ||
    uint16be(protocol_version)
```

- `client_ephemeral` 和 `server_ephemeral` 是 32 字节 X25519 公钥。
- `client_nonce` 和 `server_nonce` 是 32 字节随机数。
- 服务器签名和客户端签名都是 Ed25519 对 `T` 的签名。
- 客户端用配对时保存的服务器身份公钥验证服务器签名。
- 服务器用设备记录中保存的客户端公钥验证客户端签名。

会话密钥派生：

```text
Z = X25519(client_ephemeral_private, server_ephemeral_public)
  = X25519(server_ephemeral_private, client_ephemeral_public)

PRK = HKDF-Extract(salt = SHA-256(T), IKM = Z)

c2s_key      = HKDF-Expand(PRK, "lansync/v1/session/c2s", 32)
s2c_key      = HKDF-Expand(PRK, "lansync/v1/session/s2c", 32)
confirm_c2s  = HKDF-Expand(PRK, "lansync/v1/session/confirm-c2s", 32)
confirm_s2c  = HKDF-Expand(PRK, "lansync/v1/session/confirm-s2c", 32)

mac_c2s = HMAC-SHA256(confirm_c2s, "confirm" || SHA-256(T))
mac_s2c = HMAC-SHA256(confirm_s2c, "confirm" || SHA-256(T))
```

会话建立前，服务器保存待确认状态 60 秒。超时后丢弃临时密钥和 `session_id`，客户端必须重新发起 `auth`。

### 4.3 会话管理

| 项目 | 规则 |
| --- | --- |
| 会话标识 | `sess-` 加 32 位十六进制随机数 |
| 空闲超时 | 30 分钟 |
| 绝对超时 | 24 小时 |
| 心跳 | 客户端每 10 分钟调用 `POST /device/heartbeat`，成功后续期空闲超时 |
| 每设备并发会话 | 最多 4 个，超出时关闭最旧会话 |
| 密钥更新 | 每次重新连接都建立新会话和新密钥，不复用旧会话密钥 |
| 会话密钥上限 | 单个方向最多使用 2^31 条消息，达到后服务器要求重新认证 |
| 撤销检查 | 每个请求都检查设备记录状态；状态不是 `active` 时立即拒绝并关闭会话 |

会话密钥只保存在内存，不写入磁盘。服务器重启后所有会话失效，客户端重新认证。服务器返回 `401 session_expired` 时，客户端重新执行完整会话建立流程。

### 4.4 认证失败限制

| 条件 | 处理 |
| --- | --- |
| 单设备 5 分钟内 5 次签名或 MAC 失败 | 锁定该设备 60 秒 |
| 单设备 5 分钟内 20 次失败 | 锁定该设备 15 分钟 |
| 单设备累计 100 次失败 | 锁定直到管理员在服务器本机解除 |
| 单 IP 每分钟超过 60 次认证请求 | 返回 `429 rate_limited` |

锁定期间不执行签名验证，直接返回 `429 rate_limited`。失败计数不包含验证码和密钥内容。

## 5. 加密传输

### 5.1 TLS 与应用层加密

```mermaid
flowchart TB
    A[业务数据] --> B[应用层 AES-256-GCM Envelope]
    B --> C[HTTPS / TLS 1.3]
    C --> D[局域网]
```

TLS 保护传输过程、URL 和 Header；应用层加密保护同步数据内容，并绑定方法、路径和序号。两层同时使用。

TLS 规则：

- 只启用 TLS 1.3，禁用 TLS 1.2 及更低版本。
- 服务器使用自签名证书。
- 客户端在配对时保存证书 SHA-256，之后每次连接都校验证书指纹。
- 客户端不发送 TLS 客户端证书，客户端身份由应用层签名和会话认证完成。
- 允许的密码套件：`TLS_AES_256_GCM_SHA384`、`TLS_AES_128_GCM_SHA256`、`TLS_CHACHA20_POLY1305_SHA256`。

应用层加密规则：

- 除公开接口、配对接口和文件分块接口外，所有 API 请求和响应都使用第 5.3 节的 Envelope。
- Envelope 同时提供加密和完整性校验，并把 HTTP 方法、路径、会话和序号纳入 AAD。
- URL、查询字符串和 Header 不放置敏感参数。敏感参数一律放入加密 Body。
- 文件分块使用第 6.6 节的二进制分块格式，不复用 JSON Envelope。

### 5.2 加密算法

| 项目 | 选择 |
| --- | --- |
| 对称加密 | AES-256-GCM |
| 密钥长度 | 256 bit |
| Nonce | 96 bit |
| 认证标签 | 128 bit |
| 密钥派生 | HKDF-SHA256 |
| 摘要 | SHA-256 |
| 身份签名 | Ed25519 |
| 密钥协商 | X25519 |
| 配对密钥交换 | SPAKE2，P-256 |
| 随机数 | 操作系统 CSPRNG |

不允许使用 AES-CBC 加自行拼接哈希的方式。不允许自行实现分组密码、椭圆曲线或 PAKE。

### 5.3 Envelope

请求和响应 Body：

```json
{
  "v": 1,
  "sid": "sess-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "seq": 1001,
  "nonce": "base64url...",
  "ct": "base64url..."
}
```

| 字段 | 说明 |
| --- | --- |
| `v` | 加密协议版本，固定为 1 |
| `sid` | 会话标识 |
| `seq` | 当前方向的 64 位序号，从 1 开始，每条消息加 1 |
| `nonce` | 12 字节 Nonce，base64url 编码 |
| `ct` | 密文加 16 字节 GCM 认证标签，base64url 编码，无填充 |

Nonce 构造：

```text
nonce = 0x00000000 || uint64be(seq)
```

每个会话密钥只在一个方向使用，且会话密钥不持久化。`seq` 从 1 开始，保证同一密钥下 Nonce 不重复。接收端必须校验 `nonce` 等于上述构造结果，不一致时拒绝。

AAD 构造：

```text
AAD = UTF-8(
    "LAN-SYNC-AAD/1\n" +
    v + "\n" +
    sid + "\n" +
    seq + "\n" +
    METHOD + "\n" +
    path
)
```

- `v` 和 `seq` 使用十进制，无前导零。
- `METHOD` 使用大写 HTTP 方法。
- `path` 是请求路径，不包含查询字符串，例如 `/api/v1/sync/pull`。
- 全部为 UTF-8 字节，末尾没有换行。
- 加密请求的路径禁止包含查询字符串。

AAD 必须实际传给 AES-GCM 的附加认证数据参数。只把字段放进 JSON 不会提供完整性保护。

响应使用反方向密钥和独立的 `seq` 计数。响应 Envelope 的 `sid` 与请求相同。响应 AAD 使用对应请求的 `METHOD` 和 `path`，其余字段使用响应自身的 `v`、`sid` 和 `seq`。

单个 Envelope 明文最大 4 MiB。超过时返回 `413 payload_too_large`。

### 5.4 防重放

服务器为每个会话保存两个方向的接收状态：

| 方向 | 密钥 | 序号来源 |
| --- | --- | --- |
| 客户端到服务器 | `c2s_key` | 请求 `seq` |
| 服务器到客户端 | `s2c_key` | 响应 `seq` |

接收窗口：

- 窗口大小 1024。
- 收到 `seq > highest` 时，窗口前移并把新位置标记为已接收。
- `highest - seq >= 1024` 时拒绝。
- 窗口内已标记的位置拒绝。
- 窗口内未标记的位置接受并标记。
- 重复或过期消息返回 `409 replay_detected`，不执行任何业务逻辑。

HTTP 请求允许并发，接收端按到达顺序处理，窗口允许乱序到达。

会话结束后丢弃对应密钥和窗口状态。旧会话的请求一律返回 `401 session_expired`。

所有修改数据的接口使用 POST，并经过 Envelope 和防重放检查。公开接口和配对接口不使用 Envelope，由 TLS、验证码和限流保护。

### 5.5 错误响应

错误响应不加密，使用 HTTP 状态码和以下 JSON：

```json
{
  "error": {
    "code": "session_expired",
    "message": "session expired"
  }
}
```

| 错误码 | HTTP 状态 | 含义 |
| --- | --- | --- |
| `bad_request` | 400 | JSON 格式、字段类型或长度错误 |
| `unauthenticated` | 401 | 设备或会话不存在 |
| `session_expired` | 401 | 会话超时或已关闭 |
| `device_revoked` | 403 | 设备授权已撤销 |
| `forbidden` | 403 | 操作不被允许 |
| `pairing_failed` | 403 | 配对验证码或确认 MAC 错误 |
| `not_found` | 404 | 资源不存在 |
| `conflict` | 409 | 资源状态冲突 |
| `replay_detected` | 409 | 消息重复或序号过期 |
| `reset_required` | 409 | 游标落后于变更日志保留范围 |
| `payload_too_large` | 413 | 请求或响应超过大小限制 |
| `rate_limited` | 429 | 触发限流或锁定 |
| `internal` | 500 | 服务器内部错误 |

同步 Push 中由业务返回的冲突使用 HTTP 200 和响应里的 `conflicts` 数组，不使用上面的错误码。

### 5.6 请求示例

明文请求：

```json
{
  "after_sequence": 1200,
  "limit": 500
}
```

AAD：

```text
LAN-SYNC-AAD/1
1
sess-6a1f0c2d3e4b5a69788796a5b4c3d2e1
1002
POST
/api/v1/sync/pull
```

Envelope：

```json
{
  "v": 1,
  "sid": "sess-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "seq": 1002,
  "nonce": "AAAAAAAABLq...",
  "ct": "base64url..."
}
```

服务器解密后得到明文请求，再返回同样结构、使用 `s2c_key` 加密的响应。

## 6. API 设计

### 6.1 通用约定

- 基础路径：`/api/v1`。
- 传输：HTTPS，TLS 1.3。
- JSON 请求使用 `Content-Type: application/json`；文件分块使用 `application/octet-stream`。
- JSON：UTF-8，字段名使用下划线命名。
- 二进制：base64url，无填充。
- 时间：Unix 毫秒，64 位整数。
- 客户端和服务器必须忽略未知 JSON 字段，以便增加字段时保持兼容。
- 请求 Body 最大 4 MiB，JSON 嵌套深度最大 32 层。
- 同步接口单次最多 500 条 Change 或 500 个实体。

标识格式：

| 标识 | 格式 |
| --- | --- |
| `server_id` | 32 位十六进制 |
| `device_id` | 32 位十六进制 |
| `session_id` | `sess-` + 32 位十六进制 |
| `pairing_id` | `pair-` + 32 位十六进制 |
| `snapshot_id` | `snap-` + 32 位十六进制 |
| `transfer_id` | `xfer-` + 32 位十六进制 |
| `key_id` | `dk-` + 16 位十六进制 |
| `operation_id` | UUIDv4 字符串 |

字符串长度：

| 字段 | 长度 |
| --- | --- |
| `server_name` | 1 到 64 字节 |
| `device_name` | 1 到 64 字节 |
| `device_type` | 1 到 32 字节 |
| `collection` | 1 到 64 字节 |
| `entity_id` | 1 到 256 字节 |
| `file_id` | 1 到 64 字节 |

认证方式：

- 配对接口：不使用 Envelope，由验证码、SPAKE2 确认 MAC 和限流保护。
- 会话建立接口：不使用 Envelope，由 Ed25519 签名和确认 MAC 保护。
- 其他数据接口：使用 Envelope。会话由 Envelope 内的 `sid` 确定。
- 文件分块接口：使用 `X-Sync-Session` Header 指定会话，Body 使用二进制分块 AEAD。

### 6.2 公开接口

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/v1/server/info` | GET | 服务器信息和公钥 |
| `/api/v1/server/health` | GET | 健康检查 |

### 6.3 配对接口

#### `POST /api/v1/pairing/join`

请求：

```json
{
  "v": 1,
  "client_share": "base64url..."
}
```

响应：

```json
{
  "v": 1,
  "pairing_id": "pair-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "server_share": "base64url..."
}
```

错误：无活动会话返回 `409`，客户端提示用户在服务器端点击“添加设备”；会话已被加入返回 `409`；限流返回 `429`。

每个配对会话只接受一次 `join`。同一个 `client_share` 的重试返回相同的 `pairing_id` 和 `server_share`；不同的 `client_share` 返回 `409`，直到会话过期或取消。

#### `POST /api/v1/pairing/confirm`

请求：

```json
{
  "v": 1,
  "pairing_id": "pair-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "metadata": "base64url...",
  "mac": "base64url..."
}
```

`metadata` 解码后：

```json
{
  "device_id": "8a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "device_name": "Harmony Phone",
  "device_type": "harmonyos",
  "public_key": "base64url...",
  "key_id": "dk-3f2a1b4c5d6e7f80"
}
```

响应 `202`：

```json
{
  "state": "pending_approval"
}
```

验证码错误或 MAC 错误统一返回 `403 pairing_failed`，不区分原因。达到 5 次失败后会话失效。

#### `GET /api/v1/pairing/status?pairing_id=<id>`

等待批准：

```json
{
  "state": "pending_approval"
}
```

已批准：

```json
{
  "state": "approved",
  "metadata": "base64url...",
  "mac": "base64url..."
}
```

`metadata` 解码后：

```json
{
  "server_id": "9f2c4a7d1e8b3c5f6a0d2e4b7c9f1a3d",
  "server_name": "My Desktop",
  "protocol_version": 1,
  "public_key": "base64url...",
  "key_fingerprint": "ab12cd34...",
  "tls_certificate_sha256": "cd34ef56...",
  "capabilities": [
    "sync.snapshot",
    "sync.incremental",
    "sync.bidirectional",
    "file.upload",
    "file.download"
  ]
}
```

其他状态：`rejected`、`expired`、`cancelled`、`completed`。

#### `POST /api/v1/pairing/complete`

请求：

```json
{
  "v": 1,
  "pairing_id": "pair-6a1f0c2d3e4b5a69788796a5b4c3d2e1"
}
```

响应：

```json
{
  "state": "completed"
}
```

该接口幂等。重复调用同一个 `pairing_id` 返回 `completed`。

#### `POST /api/v1/pairing/cancel`

请求：

```json
{
  "v": 1,
  "pairing_id": "pair-6a1f0c2d3e4b5a69788796a5b4c3d2e1"
}
```

响应：

```json
{
  "state": "cancelled"
}
```

### 6.4 设备接口

#### `POST /api/v1/device/auth`

请求：

```json
{
  "v": 1,
  "device_id": "8a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "key_id": "dk-3f2a1b4c5d6e7f80",
  "client_ephemeral": "base64url...",
  "client_nonce": "base64url..."
}
```

响应：

```json
{
  "v": 1,
  "session_id": "sess-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "server_ephemeral": "base64url...",
  "server_nonce": "base64url...",
  "server_signature": "base64url...",
  "expires_in": 60
}
```

#### `POST /api/v1/device/auth/confirm`

请求：

```json
{
  "v": 1,
  "session_id": "sess-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "client_signature": "base64url...",
  "mac": "base64url..."
}
```

响应：

```json
{
  "v": 1,
  "mac": "base64url...",
  "session_expires_at": 1795833600000
}
```

#### `POST /api/v1/device/heartbeat`

加密请求：

```json
{}
```

加密响应：

```json
{
  "server_time": 1795830000000,
  "session_expires_at": 1795833600000
}
```

#### `POST /api/v1/device/info`

加密请求：

```json
{}
```

加密响应：

```json
{
  "device": {
    "device_id": "8a1f0c2d3e4b5a69788796a5b4c3d2e1",
    "device_name": "Harmony Phone",
    "device_type": "harmonyos",
    "key_id": "dk-3f2a1b4c5d6e7f80",
    "paired_at": 1795830000000,
    "last_seen_at": 1795830000000,
    "last_sync_at": 1795830000000,
    "status": "active"
  },
  "server": {
    "server_id": "9f2c4a7d1e8b3c5f6a0d2e4b7c9f1a3d",
    "server_name": "My Desktop",
    "protocol_version": 1
  }
}
```

#### `POST /api/v1/device/unpair`

加密请求：

```json
{}
```

加密响应：

```json
{
  "state": "revoked"
}
```

服务器把设备状态改为 `revoked`，关闭全部会话。客户端收到响应后删除本地配对记录。

### 6.5 同步接口

#### `POST /api/v1/sync/status`

加密请求：

```json
{
  "cursor": 1500
}
```

`cursor` 必填。首次同步传 `0`；本地游标丢失时也传 `0`。

加密响应：

```json
{
  "server_id": "9f2c4a7d1e8b3c5f6a0d2e4b7c9f1a3d",
  "protocol_version": 1,
  "latest_sequence": 1800,
  "oldest_available_sequence": 100,
  "reset_required": false,
  "collections": [
    {
      "name": "music_library",
      "schema_version": 3,
      "latest_sequence": 1800
    },
    {
      "name": "music_favorites",
      "schema_version": 2,
      "latest_sequence": 1790
    }
  ],
  "device": {
    "last_acked_sequence": 1500
  }
}
```

`cursor` 小于 `oldest_available_sequence` 时，`reset_required` 为 `true`，客户端必须执行快照。`oldest_available_sequence` 在变更日志为空时为 `0`，否则为日志中最早一条变更的 `server_sequence`。`device.last_acked_sequence` 只用于服务器统计，不用于决定客户端是否需要快照。

`collections` 来自服务器 `ContentProvider.collections()`。客户端只拉取自己的 `ContentProvider` 也声明且 `schema_version` 相同的 Collection；客户端缺失或版本不一致的 Collection 不进入快照和增量请求，由业务处理升级。

#### `POST /api/v1/sync/snapshot`

加密请求：

```json
{
  "snapshot_id": null,
  "collections": ["music_library", "music_favorites"],
  "cursor": null,
  "limit": 500
}
```

首次调用时 `snapshot_id` 和 `cursor` 为空，`collections` 必填。后续调用传入服务器返回的 `snapshot_id` 和 `next_cursor`，可以省略 `collections`。

加密响应：

```json
{
  "snapshot_id": "snap-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "snapshot_sequence": 1500,
  "items": [
    {
      "collection": "music_library",
      "entity_id": "track-001",
      "payload": {
        "title": "Example"
      },
      "updated_at": 1795830000000
    }
  ],
  "next_cursor": "base64url...",
  "done": false,
  "expires_at": 1795833600000
}
```

`done` 为 `true` 时，客户端把游标设为 `snapshot_sequence`，然后执行增量拉取。

客户端在本地事务中调用 `ContentReceiver.applySnapshot(tx, items, {source: "snapshot", snapshot_sequence})`。返回 `applied` 时继续下一页并推进快照进度；返回 `conflict` 或 `rejected` 时停止同步，游标和快照进度都不前进，由业务处理后再继续。快照内容由服务器 `ContentProvider.readSnapshot` 生成，客户端不解析 payload。

#### `POST /api/v1/sync/pull`

加密请求：

```json
{
  "after_sequence": 1500,
  "limit": 500,
  "collections": ["music_library", "music_favorites"]
}
```

`collections` 可选；省略时返回服务器全部 Collection。客户端应传入自己 `ContentProvider` 支持的 Collection。

加密响应：

```json
{
  "changes": [
    {
      "server_sequence": 1501,
      "operation_id": "5b0f0e6a-7c2d-4d8e-9f10-1a2b3c4d5e6f",
      "collection": "music_favorites",
      "entity_id": "track-001",
      "op": "upsert",
      "origin_id": "device:8a1f0c2d3e4b5a69788796a5b4c3d2e1",
      "payload": {
        "favorite": true
      },
      "server_time": 1795830001234
    }
  ],
  "next_sequence": 1501,
  "has_more": false
}
```

`after_sequence` 小于 `oldest_available_sequence` 时返回 `409 reset_required`。

客户端按 `server_sequence` 顺序在本地事务中调用 `ContentReceiver.applyChanges(tx, changes, {source: "pull"})`。只有 `applied` 或 `merged` 的变更推进游标；遇到 `rejected` 或 `conflict` 时，游标停在该变更之前，后续变更暂不应用，由业务处理后再继续。

#### `POST /api/v1/sync/push`

加密请求：

```json
{
  "changes": [
    {
      "operation_id": "7c1e2d3f-4a5b-4c6d-8e9f-0a1b2c3d4e5f",
      "collection": "music_favorites",
      "entity_id": "track-001",
      "op": "upsert",
      "payload": {
        "favorite": true
      },
      "node_time": 1795830000000
    }
  ]
}
```

加密响应：

```json
{
  "accepted": [
    {
      "operation_id": "7c1e2d3f-4a5b-4c6d-8e9f-0a1b2c3d4e5f",
      "server_sequence": 1801,
      "result": "applied"
    },
    {
      "operation_id": "9d2e3f4a-5b6c-4d7e-8f90-1a2b3c4d5e6f",
      "server_sequence": 1802,
      "result": "merged",
      "merged_operation_id": "6b7c8d9e-0f1a-4b2c-8d3e-4f5a6b7c8d9e"
    }
  ],
  "conflicts": [
    {
      "operation_id": "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d",
      "collection": "music_favorites",
      "entity_id": "track-002",
      "code": "business_conflict",
      "message": "需要合并收藏状态",
      "current": {
        "favorite": false
      }
    }
  ],
  "rejected": [
    {
      "operation_id": "4f5a6b7c-8d9e-4f1a-9b2c-3d4e5f6a7b8c",
      "code": "business_rule",
      "message": "业务拒绝该操作"
    }
  ]
}
```

服务器按请求顺序逐条处理。对每条 Change，服务器在本地事务中调用 `ContentReceiver.applyChanges(tx, changes, {source: "push"})`，并按业务返回结果处理：

| 业务结果 | 服务器行为 | 返回位置 |
| --- | --- | --- |
| `applied` | 写入原 Change，分配 `server_sequence` | `accepted`，`result` 为 `applied` |
| `merged` | 用业务返回的 payload 生成新 Change，使用新的 `operation_id`，`origin_id` 为 `server:<server_id>`，写入日志并分配 `server_sequence` | `accepted`，`result` 为 `merged`，附带 `merged_operation_id` |
| `rejected` | 不写日志，不分配序号 | `rejected` |
| `conflict` | 不写日志，不分配序号 | `conflicts` |

一条 Change 失败不影响同批次的其他 Change。同一 origin 节点重复的 `operation_id` 返回第一次的结果；同一个 `operation_id` 携带不同内容时返回 `rejected`，错误码为 `operation_id_conflict`。服务器按 `origin_id + operation_id` 去重，保留 90 天。

`rejected` 数组中的通用错误码：

| 错误码 | 含义 |
| --- | --- |
| `collection_unknown` | 服务器 `ContentProvider` 没有该 Collection |
| `operation_id_conflict` | 同一个 `operation_id` 携带了不同内容 |
| `invalid_payload` | 实体字段、大小或操作类型不符合约定 |
| `rejected_by_business` | 业务拒绝，未提供具体错误码 |

业务实现返回的 `code` 和 `message` 原样传给客户端。客户端把未知 `code` 当作不透明字符串处理，不根据错误码文本做安全判断。`conflicts` 中的 `current` 由业务提供，用于客户端业务决定合并方式。

#### `POST /api/v1/sync/ack`

加密请求：

```json
{
  "sequence": 1801
}
```

加密响应：

```json
{
  "acked": 1801
}
```

ACK 只用于服务器统计和日志保留判断。客户端正确性依赖本地保存的游标，不依赖 ACK 是否送达。

#### `POST /api/v1/sync/reset`

加密请求：

```json
{}
```

加密响应：

```json
{
  "state": "reset_required"
}
```

服务器清除该设备的同步状态，不删除业务数据。客户端丢弃本地游标并重新执行快照。

### 6.6 文件接口

文件分块接口使用二进制 Body，不使用 JSON Envelope。请求必须携带：

```text
X-Sync-Session: sess-6a1f0c2d3e4b5a69788796a5b4c3d2e1
Content-Type: application/octet-stream
```

传输记录绑定发起设备，其他设备不能使用同一个 `transfer_id`。服务器持久化传输记录和已接收分块，重启后继续。

文件接口连接两端的业务实现：

- 上传：客户端 `FileProvider.readChunk` 提供明文分块，服务器 `FileReceiver.writeChunk` 接收并落盘。
- 下载：服务器 `FileProvider.readChunk` 提供明文分块，客户端 `FileReceiver.writeChunk` 接收并落盘。
- 文件元数据由发送端 `FileProvider.stat` 提供；接收端 `FileReceiver.begin`、`complete`、`abort` 管理本地文件。

分块参数：

| 项目 | 值 |
| --- | --- |
| 分块大小 | 1 MiB |
| 单文件最大 | 10 GiB |
| 最大分块数 | 10240 |
| 并行分块 | 每个传输最多 4 个 |
| 传输有效期 | 24 小时，且不超过会话有效期 |
| 完整性校验 | 整文件 SHA-256 |

#### `POST /api/v1/files/prepare`

上传请求（加密 JSON）：

```json
{
  "direction": "upload",
  "file_id": "8d3f2a1b4c5d6e7f8091a2b3c4d5e6f7",
  "size": 10485760,
  "sha256": "e3b0c44298fc1c149afbf4c8996fb924...",
  "chunk_size": 1048576,
  "total_chunks": 10
}
```

上传响应：

```json
{
  "transfer_id": "xfer-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "received_chunks": [0, 1, 2],
  "expires_at": 1795916400000
}
```

上传请求的元数据由客户端 `FileProvider.stat` 提供。服务器收到上传请求后调用 `FileReceiver.begin`，准备本地文件。

下载请求：

```json
{
  "direction": "download",
  "file_id": "8d3f2a1b4c5d6e7f8091a2b3c4d5e6f7"
}
```

下载响应：

```json
{
  "transfer_id": "xfer-6a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "size": 10485760,
  "sha256": "e3b0c44298fc1c149afbf4c8996fb924...",
  "chunk_size": 1048576,
  "total_chunks": 10,
  "expires_at": 1795916400000
}
```

下载响应的元数据由服务器 `FileProvider.stat` 提供。客户端收到响应后调用 `FileReceiver.begin`，准备本地文件。

`file_id` 是应用层标识。服务器建立 `file_id` 到内部存储位置的映射，从不把 `file_id` 当文件路径使用。

#### `PUT /api/v1/files/{transfer_id}/chunks/{chunk_index}`

Body 为 `ciphertext || tag`。服务器验证 AEAD 后调用 `FileReceiver.writeChunk` 写入分块。重复上传同一分块且内容一致时返回成功；内容不一致时返回 `409 conflict`。

#### `GET /api/v1/files/{transfer_id}/chunks/{chunk_index}`

响应 Body 为 `ciphertext || tag`。客户端按顺序或并行请求分块，解密后调用 `FileReceiver.writeChunk` 落盘。

#### `POST /api/v1/files/{transfer_id}/complete`

加密 JSON 请求：

```json
{
  "sha256": "e3b0c44298fc1c149afbf4c8996fb924..."
}
```

服务器调用 `FileReceiver.complete` 校验整文件 SHA-256，成功后响应：

```json
{
  "state": "complete"
}
```

#### `POST /api/v1/files/{transfer_id}/status`

加密 JSON 请求：

```json
{}
```

加密响应：

```json
{
  "state": "uploading",
  "received_chunks": [0, 1, 2],
  "total_chunks": 10
}
```

#### `POST /api/v1/files/{transfer_id}/cancel`

加密 JSON 请求：

```json
{}
```

加密响应：

```json
{
  "state": "cancelled"
}
```

分块加密：

```text
transfer_key = HKDF-SHA256(
    session_key_for_direction,
    salt = UTF-8(transfer_id),
    info = "lansync/v1/file",
    32
)

nonce = 0x00000000 || uint64be(chunk_index)

AAD = UTF-8(
    "LAN-SYNC-CHUNK/1\n" +
    transfer_id + "\n" +
    chunk_index + "\n" +
    total_chunks + "\n" +
    file_size + "\n" +
    file_sha256 + "\n" +
    direction
)
```

- 上传使用 `c2s_key`，下载使用 `s2c_key`。
- 同一个 `transfer_id` 下，分块内容不可变。
- 会话结束后传输失效。客户端重新 `prepare` 时，服务器按 `file_id` 和 `sha256` 返回已接收分块。
- 接收端通过 `FileReceiver` 存储的是解密后的文件。应用层加密只保护传输，不提供静态加密。两端都必须通过文件系统权限限制访问。
- 文件接口只允许访问业务实现提供的内部映射，禁止根据客户端输入拼接路径。

## 7. 同步数据模型

### 7.1 Collection

Collection 名称满足：

- 长度 1 到 64 字节。
- 只允许小写字母、数字、下划线、点和短横线。
- 同一节点内唯一。客户端和服务器使用相同名称表示同一个 Collection。

`CollectionSpec` 只包含 `name` 和 `schema_version`。服务器和客户端各自通过 `ContentProvider.collections()` 声明本地支持的 Collection。

同步层对所有 Collection 使用同一套交付规则：变更按 `server_sequence` 传输，接收端业务决定应用、合并、拒绝或返回冲突。同步层不定义 `server-authoritative`、`bidirectional`、`append-only` 等模式，也不根据模式选择胜者。

以下策略由业务在 `ContentReceiver` 内实现，不是协议规则：

| 业务策略 | 实现方式 |
| --- | --- |
| 服务器权威 | 服务器业务拒绝客户端变更，返回 `rejected`；客户端仍然拉取服务器变更 |
| 只追加 | 业务拒绝 `delete` 和覆盖写，只接受新增 |
| 版本合并 | 业务在 payload 中携带版本号，并在 `applyChanges` 中决定合并结果 |
| 最后写入优先 | 业务自行比较时间或版本；协议不提供全局时钟 |

示例：

| 应用 | Collection 示例 |
| --- | --- |
| 音乐播放器 | `music_library`、`music_playlists`、`music_favorites`、`music_history` |
| 思维导图 | `mindmap_documents`、`mindmap_nodes` |
| 小说阅读器 | `reader_bookshelf`、`reader_bookmarks`、`reader_progress` |

### 7.2 Change

本地提交的 Change：

```json
{
  "operation_id": "7c1e2d3f-4a5b-4c6d-8e9f-0a1b2c3d4e5f",
  "collection": "music_favorites",
  "entity_id": "track-001",
  "op": "upsert",
  "payload": {
    "favorite": true
  },
  "node_time": 1795830000000
}
```

服务器保存并下发的 Change：

```json
{
  "server_sequence": 1501,
  "operation_id": "7c1e2d3f-4a5b-4c6d-8e9f-0a1b2c3d4e5f",
  "collection": "music_favorites",
  "entity_id": "track-001",
  "op": "upsert",
  "origin_id": "device:8a1f0c2d3e4b5a69788796a5b4c3d2e1",
  "payload": {
    "favorite": true
  },
  "server_time": 1795830001234
}
```

字段规则：

| 字段 | 规则 |
| --- | --- |
| `operation_id` | UUIDv4，由产生变更的节点生成，同一节点内唯一 |
| `collection` | 必须在服务器 `ContentProvider` 中声明 |
| `entity_id` | 1 到 256 字节，业务内唯一且稳定 |
| `op` | `upsert` 或 `delete`；业务决定是否允许该操作 |
| `payload` | JSON 对象，最大 256 KiB；`delete` 时为 `null`。业务需要的版本、时间等字段放在 payload 内，由业务解释 |
| `node_time` | 产生变更的节点本地时间，只用于展示。协议不使用它排序或判定冲突 |
| `server_sequence` | 服务器全局变更序号，单调递增 |
| `origin_id` | 产生变更的节点：`device:<device_id>` 或 `server:<server_id>` |

服务器对每条 Change 在同一个本地事务中调用 `ContentReceiver.applyChanges(tx, changes, {source: "push"})`，并根据返回结果显示处理：

- `applied`：写入原 Change，分配 `server_sequence`。
- `merged`：用业务返回的 payload 生成新的 Change，使用新的 `operation_id`，`origin_id` 为 `server:<server_id>`，写入变更日志并分配 `server_sequence`。
- `rejected` 或 `conflict`：不写日志，不分配序号。

事务提交后才返回处理结果。删除由业务在 `ContentReceiver` 中处理；变更日志保留 `delete` Change 90 天，快照由 `ContentProvider` 提供当前未删除内容。业务负责自己的删除标记和快照过滤。

### 7.3 游标与 ACK

- `server_sequence` 是服务器全局单调递增序号，每个被接受的 Change 占一个序号。
- 客户端保存 `last_applied_sequence`，表示已经应用到的最后一条变更。
- 拉取时传入 `after_sequence`，服务器返回大于该序号的变更。
- 客户端在本地事务中调用 `ContentReceiver.applyChanges(tx, changes, {source: "pull"})`，并在同一个事务中更新游标。业务应用失败或返回 `rejected`、`conflict` 时，游标不前进。
- 只有 `applied` 或 `merged` 的变更推进游标；遇到 `rejected` 或 `conflict` 时，游标停在该变更之前，后续变更暂不应用。
- 客户端拉取到 `origin_id` 为自己的已同步 `operation_id` 时，不重复交给业务，直接推进游标。服务器执行 `merged` 时生成新的 `operation_id`，该 Change 正常交给业务应用。
- 客户端应用完成后发送 ACK。ACK 失败不影响下次同步，客户端以本地游标为准重复拉取。
- 服务器保存每个设备的 `last_acked_sequence`，用于统计和日志保留判断。
- 变更日志保留 90 天或 1,000,000 条，以先到者为准。客户端游标早于 `oldest_available_sequence` 时，服务器返回 `reset_required`，客户端必须重新快照。

### 7.4 快照

快照创建：

1. 服务器读取当前最大 `server_sequence`，记为 `snapshot_sequence`。
2. 服务器在同一个事务中调用 `ContentProvider.readSnapshot(tx, collection, cursor, limit)`，把指定 Collection 返回的实体写入快照表。快照表只包含 `collection`、`entity_id`、`payload`、`updated_at`。
3. 快照创建在一个事务中完成，事务使用可重复读或等效隔离级别，保证 `ContentProvider` 返回的内容和 `snapshot_sequence` 一致。创建完成后，快照内容不再变化。
4. 快照有效期 1 小时。创建新快照时，服务器最多保留 4 个快照，超出时删除最旧的。
5. 单个快照最多 1,000,000 个实体。超过时返回 `413 payload_too_large`，客户端必须缩小同步范围。

快照表和变更日志必须持久化，服务器重启后继续未完成的快照和增量拉取。

快照分页：

- 按 `collection`、`entity_id` 升序排列。
- 每页最多 500 个实体或 4 MiB。
- `next_cursor` 由服务器生成，客户端不得解析或构造。
- 快照过期后返回 `409 reset_required`，客户端丢弃进度并重新创建快照。

客户端完成全部快照分页后，把游标设置为 `snapshot_sequence`，再执行增量拉取。快照期间产生的变更都在 `snapshot_sequence` 之后，增量拉取会补上。

### 7.5 同步顺序与 Outbox

两端本地写入规则：

1. 业务在本地事务中写入业务数据。
2. 业务在同一个事务中调用 `SyncEngine.submitLocalChange(tx, change)`。
3. 客户端把 Change 写入 `sync_outbox`，状态为 `pending`；服务器直接分配 `server_sequence` 并写入变更日志。
4. 服务器返回 `accepted` 后，客户端把对应 Outbox 记录标记为 `synced`；返回 `rejected` 或 `conflict` 时标记为 `rejected` 或 `conflict`，交给业务处理。

同步顺序：

1. 如果 `reset_required` 为 `true`，先完成快照。
2. 上传 Outbox 中状态为 `pending` 的 Change。
3. 拉取增量变更。
4. 应用变更并更新游标。
5. 发送 ACK。

需要快照时，顺序是：快照、上传 Outbox、拉取增量、ACK。快照应用由业务在 `ContentReceiver.applySnapshot` 中处理；业务可以读取本地未同步数据并决定如何合并，同步引擎不修改 Outbox 的 payload。快照完成后，Outbox 中状态为 `pending` 的 Change 继续上传，由服务器业务决定接受、合并或冲突。

### 7.6 冲突处理

同步层不判断冲突，也不选择胜者。冲突处理完全由接收端 `ContentReceiver` 返回的结果决定。

| 接收端结果 | 含义 | 服务器是否写日志 | 推送方后续动作 |
| --- | --- | --- | --- |
| `applied` | 业务已应用原 payload | 是，记录原 Change | Outbox 标记 `synced` |
| `merged` | 业务生成了新的 payload | 是，记录新的 Change，使用新的 `operation_id`，`origin_id` 为 `server:<server_id>` | Outbox 标记 `synced`，之后通过拉取获得 merged Change |
| `rejected` | 业务拒绝 | 否 | Outbox 标记 `rejected`，交给业务 |
| `conflict` | 业务要求先解决 | 否 | Outbox 标记 `conflict`，业务决定是否重新提交 |

Push 流程：

1. 服务器按请求顺序调用本地 `ContentReceiver.applyChanges(tx, changes, {source: "push"})`。
2. `applied` 和 `merged` 写入变更日志并分配 `server_sequence`；`rejected` 进入 `rejected`；`conflict` 进入 `conflicts`，并附带业务返回的 `current`。
3. 客户端业务收到 `conflict` 后决定新的内容，使用新的 `operation_id` 重新提交。
4. 同步引擎不自动重试冲突。业务决定重新提交的时机和内容。

Pull 流程：

1. 客户端按 `server_sequence` 顺序处理 Change；自己的已同步 `operation_id` 直接推进游标，其余交给本地 `ContentReceiver.applyChanges(tx, changes, {source: "pull"})`。
2. `applied` 和 `merged` 推进游标。
3. `rejected` 或 `conflict` 时游标停在该变更之前，业务处理后重新调用接收流程，接收成功后继续。
4. 业务可以在处理冲突时读取自己的业务数据和当前 Change 的 payload。

Snapshot 流程：

- `ContentReceiver.applySnapshot` 返回 `applied` 时继续分页并推进快照进度。
- 返回 `conflict` 或 `rejected` 时停止，业务处理后再继续。
- 业务可以在 `applySnapshot` 中把本地未同步数据与快照合并。

协议不提供实体版本比较。业务需要的版本号、时间戳、字段版本等放在 `payload` 内，由业务自行解释。`server_sequence` 是唯一的全局顺序，`node_time` 只用于展示。

以下策略全部由业务实现，协议不提供默认行为：

- 服务器权威：服务器业务在 `ContentReceiver` 中拒绝客户端变更。
- 只追加：业务拒绝 `delete` 和覆盖写。
- 版本合并：业务在 payload 中携带版本，并在 `applyChanges` 中比较和合并。
- 最后写入优先：业务自行比较时间和节点标识，并承担设备时钟偏差的风险。

### 7.7 同步调度

| 触发条件 | 行为 |
| --- | --- |
| 应用启动 | 立即同步 |
| 网络恢复 | 立即同步 |
| 回到前台 | 立即同步 |
| 前台定时 | 每 60 秒同步一次 |
| 用户手动同步 | 立即同步 |
| 进入后台 | 停止定时同步；平台允许时改为每 5 分钟一次 |
| 服务器离线 | 暂停同步，按 5、10、20、30、60 秒退避重连 |

- 同一设备同一时间只允许一个同步任务，使用互斥锁保护。
- 每次同步加入 ±20% 随机抖动。
- 单个 HTTP 请求超时 30 秒。
- 快照单页请求超时 60 秒。
- 同步失败按退避重试，不丢弃 Outbox。

## 8. 设备管理

设备管理只在服务器本机界面和命令行提供，不通过网络暴露。

管理界面展示：

| 信息 | 说明 |
| --- | --- |
| 设备名称 | 配对时上报，可修改 |
| 设备类型 | `harmonyos`、`desktop` 等 |
| 设备 ID | 显示前 8 位和后 8 位 |
| 配对时间 | 首次配对时间 |
| 最后在线时间 | 最近一次心跳或请求 |
| 最后同步时间 | 最近一次 ACK 时间 |
| 设备状态 | 在线、离线 |
| 授权状态 | `active`、`revoked` |
| 密钥 ID | 当前 `key_id` |
| 当前会话数 | 活跃会话数量 |

管理员操作：

- 修改设备名称。
- 查看设备详情。
- 断开设备当前会话。
- 撤销设备授权。
- 删除已撤销且超过 90 天的记录。

撤销授权必须立即生效：

- 设备记录状态立即改为 `revoked`。
- 服务器立即关闭该设备所有会话。
- 每个后续请求在会话查找阶段检查设备状态。
- 客户端收到 `403 device_revoked` 后删除本地配对记录并停止同步。

设备数量上限为 32 台。达到上限时，服务器本机界面要求先撤销旧设备。

## 9. 安全要求

| 编号 | 要求 |
| --- | --- |
| S1 | 只启用 TLS 1.3；客户端必须校验证书 SHA-256 与配对记录一致。 |
| S2 | 验证码只显示在服务器本机；120 秒有效；单次使用；最多 5 次失败。 |
| S3 | 验证码不经过网络传输，不写入日志、分析事件和崩溃报告。 |
| S4 | 配对使用 SPAKE2；禁止用验证码或验证码哈希直接派生长期密钥。 |
| S5 | 每台客户端使用独立 Ed25519 身份密钥；服务器只保存公钥；不存在全局 AES Key。 |
| S6 | 身份私钥、TLS 私钥必须保存在操作系统安全存储，不得写入普通配置文件。 |
| S7 | 所有数据接口使用 AES-256-GCM Envelope；AAD 必须包含版本、会话、序号、方法和路径。 |
| S8 | Nonce 必须是 `0x00000000 || uint64be(seq)`；同一会话密钥下禁止重复。 |
| S9 | 接收端必须执行 1024 位重放窗口检查。 |
| S10 | 撤销设备后必须立即关闭会话并拒绝后续请求。 |
| S11 | 客户端在 `server_id`、身份公钥指纹或 TLS 证书指纹变化时必须阻止连接。 |
| S12 | 文件接口只能使用内部映射路径；禁止根据客户端输入拼接文件路径。 |
| S13 | 请求 Body 限制 4 MiB，JSON 深度限制 32 层，同步批次限制 500 条。 |
| S14 | 配对、认证和同步接口必须限流；失败计数不记录敏感内容。 |
| S15 | 日志禁止记录验证码、私钥、会话密钥、明文同步数据和完整 Token。 |
| S16 | 服务器只在本机提供管理入口，不暴露设备列表和撤销接口。 |
| S17 | 只使用经过审查的标准密码库；禁止自行实现密码学算法。 |
| S18 | 服务器备份必须包含身份密钥和 TLS 密钥；丢失后所有设备重新配对。 |
| S19 | 同步引擎不得绕过 `ContentProvider`、`ContentReceiver`、`FileProvider`、`FileReceiver` 直接读写业务数据或业务文件。 |
| S20 | 业务数据、Outbox、变更日志和游标必须在同一个事务边界内提交；不满足时不得启用自动同步。 |

## 10. 模块划分

### 10.1 服务器模块

| 模块 | 职责 |
| --- | --- |
| `MdnsServer` | 注册和更新 mDNS 服务 |
| `ServerIdentity` | 生成、加载和备份服务器身份与 TLS 证书 |
| `PairingManager` | 验证码、SPAKE2、配对状态机、设备批准 |
| `DeviceRegistry` | 设备记录、授权状态、撤销 |
| `SessionManager` | 会话建立、密钥派生、超时、重放窗口 |
| `CryptoTransport` | Envelope 加解密、AAD 校验、错误映射 |
| `SyncApiServer` | 同步接口和文件接口 |
| `SyncEngine` | 调用本地内容接口，协调推送、拉取、快照和游标 |
| `ChangeLog` | 变更日志、`server_sequence`、操作幂等 |
| `SnapshotManager` | 通过 `ContentProvider` 创建快照、分页、过期清理 |
| `FileTransferManager` | 文件元数据、分块校验、断点续传、调用文件接口 |
| `ContentProvider` | 服务器业务实现：声明 Collection、读取快照 |
| `ContentReceiver` | 服务器业务实现：应用变更、处理冲突 |
| `FileProvider` | 服务器业务实现：提供文件元数据和分块 |
| `FileReceiver` | 服务器业务实现：接收并提交文件 |
| `LocalAdminUi` | 本机设备管理、验证码显示、授权操作 |

### 10.2 客户端模块

| 模块 | 职责 |
| --- | --- |
| `SyncDiscoveryService` | mDNS 浏览、健康检查、服务器过滤 |
| `SyncConnectionManager` | 连接、重连、地址选择、退避 |
| `PairingClient` | 验证码输入、SPAKE2、配对状态轮询 |
| `DeviceCredentialStore` | 保存设备私钥、服务器公钥和指纹 |
| `SyncAuthenticator` | 会话建立、签名、密钥派生 |
| `CryptoTransport` | Envelope 加解密、Nonce 和序号管理 |
| `SyncClient` | 同步接口调用 |
| `SyncStateStore` | 游标、ACK、快照进度 |
| `Outbox` | 本地待上传变更、幂等重试 |
| `FileTransferClient` | 分块上传、下载、续传、调用文件接口 |
| `SyncScheduler` | 触发同步、互斥、退避 |
| `ContentProvider` | 客户端业务实现：声明 Collection、读取快照 |
| `ContentReceiver` | 客户端业务实现：应用变更、处理冲突 |
| `FileProvider` | 客户端业务实现：提供文件元数据和分块 |
| `FileReceiver` | 客户端业务实现：接收并提交文件 |

### 10.3 模块关系

```mermaid
flowchart TB
    subgraph Client[客户端]
        D[SyncDiscoveryService] --> CM[SyncConnectionManager]
        CM --> PC[PairingClient]
        CM --> SA[SyncAuthenticator]
        SA --> CT[CryptoTransport]
        CT --> SC[SyncClient]
        SC --> SS[SyncStateStore]
        SC --> OB[Outbox]
        SC --> FT[FileTransferClient]
        SC --> CP[ContentProvider]
        SC --> CR[ContentReceiver]
        FT --> FP[FileProvider]
        FT --> FR[FileReceiver]
        PC --> CS[DeviceCredentialStore]
        SA --> CS
    end

    subgraph Server[服务器]
        MD[MdnsServer] --> API[SyncApiServer]
        API --> PM[PairingManager]
        API --> DR[DeviceRegistry]
        API --> SM[SessionManager]
        API --> CT2[CryptoTransport]
        API --> SY[SyncEngine]
        SY --> CL[ChangeLog]
        SY --> SN[SnapshotManager]
        SY --> CP2[ContentProvider]
        SY --> CR2[ContentReceiver]
        API --> FM[FileTransferManager]
        FM --> FP2[FileProvider]
        FM --> FR2[FileReceiver]
    end
```

### 10.4 业务接口

同步引擎和业务实现之间只有第 1.6 节的四组接口，以及本地写入接口：

```text
interface SyncEngine {
  submitLocalChange(tx, change): void
}
```

- 服务器和客户端都必须实现 `ContentProvider`、`ContentReceiver`、`FileProvider`、`FileReceiver`。
- `CollectionSpec` 只包含 `name` 和 `schema_version`；冲突在 `ContentReceiver` 内由业务处理。
- 同一套 SDK 供多个应用复用。应用只实现四组业务接口，不重复实现 mDNS、配对、会话、加密、游标、分块和文件传输。

## 11. 协议参数

| 配置项 | 值 |
| --- | --- |
| mDNS 服务类型 | `_lansync._tcp.local.` |
| 默认端口 | 18443 |
| mDNS 定时浏览 | 45 秒 |
| 离线重连退避 | 5、10、20、30、60 秒 |
| 验证码 | 6 位十进制数字 |
| 验证码有效期 | 120 秒 |
| 验证码失败上限 | 5 次 |
| 配对批准窗口 | 120 秒 |
| 配对会话总时长 | 5 分钟 |
| PAKE | SPAKE2，P-256，SHA-256，RFC 9382 |
| 身份签名 | Ed25519 |
| 会话密钥协商 | X25519 |
| 密钥派生 | HKDF-SHA256 |
| 会话加密 | AES-256-GCM |
| GCM Tag | 128 bit |
| Nonce | 96 bit |
| 会话空闲超时 | 30 分钟 |
| 会话绝对超时 | 24 小时 |
| 心跳间隔 | 10 分钟 |
| 每设备会话数 | 4 |
| 重放窗口 | 1024 |
| Envelope 最大值 | 4 MiB |
| 同步批次 | 500 条 Change |
| 快照分页 | 500 个实体或 4 MiB |
| 快照有效期 | 1 小时 |
| 快照实体上限 | 1,000,000 |
| 变更日志保留 | 90 天或 1,000,000 条 |
| Tombstone 保留 | 90 天 |
| 操作幂等保留 | 90 天 |
| 文件分块 | 1 MiB |
| 文件最大值 | 10 GiB |
| 文件并行分块 | 4 |
| 文件传输有效期 | 24 小时 |
| 同步间隔 | 前台 60 秒 |
| 设备上限 | 32 台 |
| 请求超时 | 30 秒 |
| 快照页超时 | 60 秒 |

## 12. 开发阶段与验收

### 阶段 1：发现、身份与配对

实现：

- mDNS 注册与发现。
- 服务器身份、TLS 证书、指纹。
- 验证码和 SPAKE2 配对。
- 配对状态机、设备批准、设备记录。
- 客户端身份密钥生成和安全存储。

验收：

- 两台设备在 120 秒内完成配对。
- 错误验证码连续输入 5 次后会话失效。
- 服务器重启后配对仍然有效。
- 伪造 `sid` 或 `fp` 的广播不能建立连接。
- 服务器身份公钥变化时客户端阻止连接。

### 阶段 2：加密会话与设备管理

实现：

- Ed25519 签名认证。
- X25519 会话密钥协商。
- AES-256-GCM Envelope。
- 序号、Nonce、重放窗口。
- 心跳、超时、撤销。
- 单服务器过滤逻辑。

验收：

- 已配对设备完成会话建立。
- 篡改 Envelope、AAD 或 Nonce 的请求被拒绝。
- 重放请求返回 `replay_detected`。
- 撤销设备后下一个请求返回 `device_revoked`。
- 客户端只连接已配对服务器，忽略其他服务器。
- 一台服务器同时服务 4 台客户端，各自密钥独立。

### 阶段 3：基础同步

实现：

- Collection 声明和内容接口。
- 快照创建、分页、过期。
- 变更日志、`server_sequence`、Tombstone。
- Pull、Push、ACK、Reset。
- Outbox 和业务冲突结果处理。

验收：

- 新客户端完成全量快照后只拉取增量。
- 客户端离线修改后恢复同步，变更进入 Outbox 并成功上传。
- 并发修改同一实体时，接收端业务通过 `ContentReceiver` 返回 `merged` 或 `conflict`，同步引擎按结果推进或暂停。
- 重复上传同一个 `operation_id` 不产生重复变更。
- 游标落后于日志保留范围时返回 `reset_required`。
- 服务器和客户端各实现一套 `ContentProvider` 和 `ContentReceiver`，替换业务实现不需要修改同步引擎。

### 阶段 4：文件传输

实现：

- 文件元数据和传输记录。
- 分块 AEAD、Nonce、AAD。
- 断点续传、并行分块。
- 整文件 SHA-256 校验。
- 路径隔离。
- 服务器和客户端各实现 `FileProvider` 和 `FileReceiver`。

验收：

- 上传 100 MiB 文件，客户端 `FileProvider` 提供分块，服务器 `FileReceiver` 落盘；中断后继续完成，最终 SHA-256 一致。
- 下载 100 MiB 文件，服务器 `FileProvider` 提供分块，客户端 `FileReceiver` 落盘；中断后继续完成。
- 篡改分块或 AAD 时接收端拒绝。
- 不同传输之间 Nonce 和密钥不复用。
- 客户端传入包含 `../` 的 `file_id` 不能访问映射目录之外的文件。
- 传输过期后返回明确错误，客户端重新 `prepare`。

### 阶段 5：SDK 与多应用复用

实现：

- 客户端 SDK 和服务器 SDK。
- 服务器和客户端各实现一套四组业务接口。
- 同步调度、退避、状态恢复。
- 两个应用的业务实现。

验收：

- 音乐播放器和另一个独立应用复用同一套发现、配对、会话、加密和同步代码。
- 服务器和客户端各自实现 `ContentProvider`、`ContentReceiver`、`FileProvider`、`FileReceiver`；替换业务实现不需要修改同步引擎。
- 32 台设备同时在线时，单台设备同步不影响其他设备。
- 连续运行 24 小时，无会话泄漏、无重复变更、无游标回退。

## 13. v1 不包含的功能

| 功能 | 说明 |
| --- | --- |
| 多服务器配对 | 一个客户端只与一个服务器配对。 |
| WebSocket 实时通知 | 客户端使用轮询。 |
| 远程或跨网段同步 | 只支持局域网直连。 |
| 协议内置冲突策略 | 冲突、合并、拒绝均由 `ContentReceiver` 业务实现。 |
| 同步层直接读写业务数据库 | 业务数据只通过第 1.6 节的四组接口访问。 |
| 文件静态加密 | 文件在两端由 `FileReceiver` 解密存储，由文件系统权限保护。 |
| 本地数据库加密 | 由各应用自行处理，协议不规定本地存储格式。 |
| 不重新配对的密钥轮换 | 客户端身份或服务器身份变化时必须重新配对。 |
| 多用户账号 | 设备授权是唯一的访问控制。 |
| 网络管理 API | 设备管理只在服务器本机提供。 |

## 14. 版本演进

- 协议主版本不兼容时，服务器在 `/server/info` 返回新版本，旧客户端停止同步并提示升级。
- 新增可选字段时只增加次版本，客户端和服务器都忽略未知字段。
- 新增能力通过 `capabilities` 声明，客户端根据能力启用功能，不根据协议版本猜测。
- 修改 AAD、密钥派生标签、Nonce 构造或签名原文时，必须提升主版本。
