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
| `music_covers` | 手机 → 电脑 | 在线下载封面（Base64）；桌面无外置封面时旁路落盘 |

音频本体不进 Change payload，走 File Transfer（`file_id` → 分块 AES-GCM）。封面电脑→手机仍走 `cover_file_id` File Transfer。

## 构建

### 桌面（macOS / Windows）

`./build.sh` 在 `-g` / `-b` 前会自动调用 `tools/build_lan_sync.sh`。缺 `lan-sync-protocol` 时会从 Gitee 克隆。桌面编译默认启用 `WITH_LAN_SYNC`，编库失败则中止。

Unix 宿主始终 `cargo --release`。Windows MSVC 为对齐静态 CRT：Release 走 cargo release（`/MT`），Debug 走 cargo debug（`/MTd`，crate 的 `[profile.dev]` 已按 release 优化）。

```bash
./build.sh Debug -g -b
```

产物落到 `third-parties/lan-sync/`（Unix 为 `liblan_sync.a`，Windows 为 `lan_sync.lib`），CMake 检测到后定义 `WITH_LAN_SYNC` 并链接。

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
4. 业务实现 `MusicSyncNode`：曲目/歌单/评分/收藏/播放历史/歌词快照已导出（收藏暂由评分≥4 星映射）；`file_stat` / `file_read_chunk` 已接 FileProvider。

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
| `cover_file_id` | 可选；目录级外置封面键 `cover:{Media::ID}`（仅桌面扫到同目录封面图时导出） |

音频内容 `sha256` 不进快照、也不入库：客户端请求传文件时由 `file_stat` / `prepare` 再算。鸿蒙按 `files/by-sha/{sha256}` 落盘；若该路径已存在则 `file_begin` 跳过传输。

### `music_playlists` payload v1

`entity_id`：桌面 `Playlist::id` 十进制。`updated_at`：`timeModified * 1000`。

| payload 字段 | 说明 |
| --- | --- |
| `name` | 歌单名 |
| `rating` | 可选，归一到 0–5 |
| `deleted` | 快照/增量删除标记 |

### `music_playlist_tracks` payload v1

`entity_id`：`{playlist_id}:{track_id}`。`updated_at`：所属歌单的修改时间。

| payload 字段 | 说明 |
| --- | --- |
| `playlist_id` `track_id` | 字符串形式的桌面 ID |
| `position` | 歌单内顺序（从 0 起） |
| `deleted` | 成员删除标记 |

### `music_ratings` payload v1

`entity_id`：曲目 `Media::ID` 十进制。仅导出评分 > 0 的曲目。

| payload 字段 | 说明 |
| --- | --- |
| `rating` | 0–5 |
| `deleted` | 清除评分 |

### `music_favorites` payload v1

`entity_id`：曲目 `Media::ID` 十进制。桌面暂无独立收藏字段，当前把评分 ≥4 星导出为收藏。

| payload 字段 | 说明 |
| --- | --- |
| `favorite` | 是否收藏 |
| `deleted` | 取消收藏 |

### `music_play_history` payload v1

`entity_id`：`{track_id}:{played_at_ms}`。仅导出近 30 天；游标按表行 `id`：`music_play_history:{rowId}`。

| payload 字段 | 说明 |
| --- | --- |
| `track_id` | 桌面 `Media::ID` 十进制 |
| `played_at` | epoch ms |
| `deleted` | 删除标记（MVP 快照一般不发） |

### `music_lyrics` payload v1

`entity_id`：曲目 id。正文写入 collection（不走 File Transfer）；单条上限约 256 KiB。

| payload 字段 | 说明 |
| --- | --- |
| `track_id` | 曲目 id |
| `content` | LRC/文本歌词 |
| `source` | `lrc` / `embedded` / `txt` |
| `offset_ms` | MVP 固定 0 |
| `deleted` | 清除歌词 |

### `music_covers` payload v1

`entity_id`：曲目 `Media::ID` 十进制。图片写入 collection（Base64，不走 File Transfer）；原始字节上限 512 KiB。仅手机→电脑；桌面不导出该 collection 快照。

| payload 字段 | 说明 |
| --- | --- |
| `track_id` | 曲目 id |
| `content_b64` | 图片 Base64 |
| `ext` | `.jpg` / `.png` / `.gif` / `.bmp` |
| `source` | 如 `online` |
| `deleted` | 预留；桌面暂不因删除而抹掉外置封面 |

桌面 apply：歌曲目录尚无外置封面时，写到 `{歌名}{ext}`；已有外置封面则跳过（仍计 applied）。

## 鸿蒙集成点

1. 侧滑菜单「同步」→ `SyncPage`：状态、进度、后台自动同步；未配对引导「加入」。
2. `JoinPage`：发现、手动连接（IP:端口）、验证码配对；成功后自动同步并回同步中心。
3. `SyncService`：发现/配对/会话/启动与回前台自动同步；`setApplyHandler` 把快照落到曲库；同步流程中始终拉取全部待下载音频（失败/未完成项下次自动或「立即同步」继续）。
4. `SyncApplyService`：写入曲目、歌单、评分、收藏、播放历史、歌词（用户本地/在线歌词不被同步覆盖）。
5. `SyncFileService`：元数据同步后先按 `sync_cover_file_id` 拉目录封面（`cover:` → `.jpg`），再按 `sync_file_id` 拉音频；`prepare` 算出 sha256 后若 `files/by-sha/{sha}` 已存在则跳过分块；新下载按 sha256 校验（失败删坏文件并待重试）并落盘到 by-sha；无目录封面时音频落盘后尝试内嵌图抽取；电脑删曲后鸿蒙 `setMissing` 清理沙箱音频与封面（多曲共享同一路径时按引用计数保留）。不提供按专辑/歌单勾选下载。
6. `SyncOutboxService`：手机收藏/评分/歌单（含新建）/成员与改名删除/播放历史/用户歌词与偏移/在线下载封面写入 SQLite outbox；`syncOnce` 前经 `lansync_client_enqueue_changes` 刷入 Rust MemoryOutbox 并 push。桌面 `cbApplyChanges` 落地评分、收藏（≥4 星映射）、歌单改名/删/成员与排序、手机新建歌单 `Merged`（回传 `assigned_id`）、播放历史、旁路 `.lrc` 歌词与偏移、旁路封面图。

## 状态

| 项 | 状态 |
| --- | --- |
| 协议核心 crate | 已有 |
| runtime + FFI | 已接入主仓；含 download_file / enqueue_changes |
| 桌面 C++ 包装与 CMake | 可启停；快照 + FileProvider（含 `cover:`）；apply 已接评分/收藏/歌单/历史/歌词/封面 |
| 完整媒体库 Provider | 电脑→手机主路径已接齐；手机→电脑收藏/评分/歌单（含新建 id 融合）/历史/用户歌词与偏移/在线封面已接 |
| 鸿蒙 NAPI + SyncPage | UI + 自动同步 + 全量落库 + 封面/音频下载（SHA）+ 删曲清盘 + outbox 回写（含封面） |
