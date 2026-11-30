# LAN Sync 集成说明

桌面端（C++）与鸿蒙端通过 `lan-sync-protocol`（Rust crate `lan-sync`）共享同一套局域网同步协议。

## 分层

```mermaid
flowchart TB
  subgraph hosts [宿主应用]
    Desktop["桌面 MusicPlayer<br/>C++ LanSync 包装"]
    Ohos["鸿蒙客户端<br/>ArkTS + NAPI"]
  end

  subgraph ffi [C FFI]
    Header["lan_sync.h"]
  end

  subgraph rust [lan-sync crate]
    Runtime["runtime：HTTPS + mDNS + 编排"]
    Core["core：配对 / 会话 / Envelope / 同步引擎"]
  end

  subgraph business [业务接口回调]
    CP["ContentProvider / Receiver"]
    FP["FileProvider / Receiver"]
  end

  Desktop --> Header
  Ohos --> Header
  Header --> Runtime
  Runtime --> Core
  Runtime --> CP
  Runtime --> FP
```

| 层 | 位置 | 职责 |
| --- | --- | --- |
| 协议核心 | `lan-sync-protocol/src/{crypto,pairing,auth,sync,...}` | SPAKE2、会话、Envelope、变更日志、快照 |
| 运行时 | `lan-sync-protocol/src/runtime`（feature `runtime`） | HTTPS 服务/客户端、mDNS、身份持久化、调度 |
| C ABI | `lan-sync-protocol/src/ffi` + `include/lan_sync.h`（feature `ffi`） | 给 C++ / NAPI 调用 |
| 桌面包装 | `LanSync/` | 启动服务端或客户端、配对 UI 钩子、媒体库回调 |
| 鸿蒙包装 | `ohos/.../ets/sync` + `ohos/.../cpp/lansync` | 仅客户端：发现、配对、同步、曲库落库 |

## 角色

| 平台 | 角色 | 说明 |
| --- | --- | --- |
| 桌面 | 默认同步服务器，也可切客户端 | 给鸿蒙等设备提供曲库；也可连另一台桌面/NAS |
| 鸿蒙 | 仅客户端 | 发现电脑、配对、拉元数据与音频文件 |

同一客户端同一时间只与一台服务器配对（协议约束）。

## 产品标识与能力

- `product`：`MusicPlayer`
- 默认能力：`sync.snapshot`、`sync.incremental`、`sync.bidirectional`、`file.upload`、`file.download`
- 默认端口：`18443`（HTTPS，自签名证书；配对后固定证书指纹）

## 音乐 Collection（v1）

| Collection | 方向 | payload 概要 |
| --- | --- | --- |
| `music_tracks` | 电脑 → 手机为主 | 曲目元数据、`file_id`、封面引用 |
| `music_playlists` | 双向 | 歌单元数据 |
| `music_playlist_tracks` | 双向 | 歌单内曲目顺序 |
| `music_favorites` | 双向 | 收藏 |
| `music_ratings` | 双向 | 评分 |
| `music_play_history` | 双向 | 播放记录 |
| `music_lyrics` | 双向 | 歌词文本与匹配关系 |

音频本体不进 Change payload，走 File Transfer（`file_id` → 分块 AES-GCM）。

## 构建

### 桌面（macOS / Windows）

`./build.sh` 在 `-g` / `-b` 前会自动调用 `tools/build_lan_sync.sh`（Debug → debug，Release → release），无需手动预编译。

```bash
./build.sh Debug -g -b
```

产物落到 `third-parties/lan-sync/`，CMake 检测到 `liblan_sync.a` 后定义 `WITH_LAN_SYNC` 并链接。

`Cargo.toml` feature：

- 默认：仅协议核心（无 unsafe）
- `runtime`：HTTP/TLS/mDNS
- `ffi`：含 `runtime` + C ABI（`staticlib` / `cdylib`）

### 鸿蒙

```bash
# 编 HAP（自动尝试 build_lan_sync_ohos.sh，再 hvigor assembleHap）
./build.sh -o
./build.sh Debug -o
```

需要 DevEco / `hvigorw`（可用 `HVIGORW`、`DEVECO_SDK_HOME`、`NODE_HOME`）。

`tools/build_lan_sync_ohos.sh` 会自动：探测 DevEco OHOS native SDK、`rustup target add`、用 SDK 自带 `*-ohos-clang` 作 linker、把 `liblan_sync` 装到 `ohos/entry/libs/<abi>/`。

DevEco 内 Run/Deploy：`entry/hvigorfile.ts` 与 `cpp/lansync/CMakeLists.txt` 都会在缺库时自动调用该脚本，无需手动预编译。

NAPI 模块 `lansync` 封装 FFI；ArkTS `SyncService` 驱动 `SyncPage`。

## 桌面集成点

1. 偏好 `LanSync.Role`=`server`|`client`（空=未选择）。启动时：server 自动起 HTTPS；client 初始化并尝试自动同步。
2. 浏览器媒体中心 `/sync`：首次进入引导选择角色；日常为「主面板 + Settings」；Settings 可改角色（改后立即按角色启停/同步）。
3. REST：`/api/v1/sync/status`、`/sync/settings`、`/sync/client/*`、`/sync/server/start|stop|pairing|approve|reject|devices`。
4. 业务实现 `MusicSyncNode`：`music_tracks` 已从 `CMediaLibrary` 导出快照；`file_stat` / `file_read_chunk` 已接 FileProvider；歌单仍逐步接全。

与现有 `LocalServer`（媒体中心，HTTP `12120`）分离：LAN Sync 使用独立端口与 TLS。

### `music_tracks` payload v1

顶层 Entity：`collection` / `entity_id`（桌面 `Media::ID` 十进制） / `updated_at` / `payload`。

| payload 字段 | 说明 |
| --- | --- |
| `title` `artist` `album` `album_artist` | 文本元数据 |
| `duration` | 秒 |
| `track_no` `year` `genre` | 可选 |
| `source_path` | 桌面本地路径（手机仅作展示/去重） |
| `file_size` `added_at` `rating` `play_count` `deleted` | 元数据；`rating` 已归一到 0–5 |
| `file_id` | 音频传输键：优先 `media:{Media::ID}`；兼容旧的 `path:…` / `musicHash` |

## 鸿蒙集成点

1. 侧滑菜单「同步」→ `SyncPage`：状态、进度、后台自动同步；未配对引导「加入」。
2. `JoinPage`：发现、手动连接、验证码配对；成功后自动同步并回同步中心。
3. `SyncService`：发现/配对/会话/启动与回前台自动同步；`setApplyHandler` 把快照落到曲库。
4. `SyncApplyService` + `TrackRepository.upsertFromSync`：写入曲目元数据与 `sync_file_id`。
5. `SyncFileService`：元数据同步后按 `sync_file_id` 调用 `lansync.downloadFile` 落盘并回写 `file_path`。

## 状态

| 项 | 状态 |
| --- | --- |
| 协议核心 crate | 已有 |
| runtime + FFI | 已接入主仓；含 `lansync_client_download_file` |
| 桌面 C++ 包装与 CMake | 可启停；`music_tracks` 快照 + FileProvider |
| 完整媒体库 Provider | 曲目元数据与音频下载已接；歌单待续 |
| 鸿蒙 NAPI + SyncPage | UI + 自动同步 + 元数据落库 + 音频下载队列 |
