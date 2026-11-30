# 鸿蒙原生音乐播放器（V1）

对应产品文档：[docs/harmonyos-player.md](../docs/harmonyos-player.md)，本工程实现其中的 **V1：原生播放器基础版**。

## 环境

- DevEco Studio 6.1（本机验证使用）
- HarmonyOS SDK API 23，工程 `compatibleSdkVersion` 为 5.0.0(12)
- ArkTS / ArkUI，Stage 模型

命令行构建（推荐，从仓库根目录）：

```bash
./build.sh -o            # Release HAP
./build.sh Debug -o      # Debug HAP
```

会自动编译 `liblan_sync`（`tools/build_lan_sync_ohos.sh`：自动装 Rust ohos target、用 DevEco clang 链接），再调用 `hvigorw assembleHap`。DevEco IDE 内 Run/Deploy 同样会经 `entry/hvigorfile.ts` / CMake 自动编库，无需手动预编译。可用环境变量 `HVIGORW` / `DEVECO_SDK_HOME` / `OHOS_NATIVE_HOME` / `NODE_HOME`。

手动调用 hvigor：

```bash
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export NODE_HOME=/Applications/DevEco-Studio.app/Contents/tools/node
/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw assembleHap
```

输出：`entry/build/default/outputs/default/entry-default-unsigned.hap`。

在真机或模拟器运行前，需要在 DevEco Studio 里配置签名（`build-profile.json5` 的 `signingConfigs`），然后安装 HAP。

## 已实现功能

- 本地音乐导入：系统音频选择器，复制到应用沙箱，读取标题、艺术家、专辑、时长和封面。
- 曲库：歌曲 / 专辑 / 艺术家 / 歌单 / 收藏 / 评分筛选。
- 搜索：歌曲、专辑、艺术家、歌单、歌词正文，查询直接走数据库。
- 播放：播放、暂停、上一首、下一首、进度拖动；随机播放和循环模式（列表循环 / 单曲循环 / 顺序播放）是两个独立按钮；播放页提供应用内音量滑杆。
- 播放队列：下一首播放、追加到队列、上移、下移、移除、清空。
- 首页主 Tab（在浮动播放栏上方）：音乐库 / 播放队列 / 播放历史；侧栏与旧独立页入口均切到对应 Tab。
- 播放历史：按日查看、最常歌曲（全部/近 30 天）、最常专辑。
- 临时插播：列表菜单「立即插播」插入当前曲之后并马上播放。
- 本地存储：设置页展示音频/封面/歌词占用与待下载；统计含手动导入与局域网同步落盘；可清理失效与孤儿文件。
- 歌单：新建、重命名、删除、添加歌曲、移除歌曲；列表菜单可上移/下移调整顺序；新建歌单可经同步融合为桌面 id 并回写。
- 收藏：列表长按菜单收藏，播放页收藏按钮。
- 评分：播放页可点星评分（0–5）；曲库可按最低星级筛选；本地与同步均把 ≥4 星映射为收藏。
- 全屏播放页：专辑封面按宽度铺满；控制区背景取封面主色并压暗渐变；切歌时封面与主色淡入淡出；显示专辑名与歌曲信息；左右滑动或点击顶部文字在封面/歌词/队列间切换；底部播控贴到屏幕最底部。
- 统一侧滑菜单：含音乐库、播放队列、播放历史、正在播放、同步、设置。
- 启动默认进入正在播放页，并默认显示歌词；封面与歌词可左右滑动或点击顶部文字切换。
- 歌词：沉浸式逐行高亮与上下行淡化、双语歌词（可关上下排列）、Enhanced LRC 逐字进度、自动滚动、手动滚动后暂停跟随并显示“回到当前”、点击跳转；悬浮工具栏提供在线搜索、本地 LRC/TXT 导入和偏移滑杆，触摸歌词区域时显示、3 秒无操作后隐藏；偏移可回写电脑。
- 在线歌词：切歌后若无歌词则自动搜索，仅当歌手与标题都匹配（匹配分 ≥ 60）时下载；搜索结果缓存 30 天。也可手动搜索（MiniLyrics / `MLProtocol`）。搜索页「搜索」旁有「无歌词」，可清除错误歌词并停止自动搜索。
- 在线封面：切歌后若无封面，先尝试内嵌抽取，再按 MusicBrainz → 国内源（网易云 / iTunes 港台美区）搜索下载；设置页可关自动下载或指定来源；同查询 30 天内不重试。落盘 `covers/{trackId}.jpg`。
- 后台播放：AVSession 系统播控、锁屏信息、耳机按键、`AUDIO_PLAYBACK` 后台长任务、音频中断处理；耳机/蓝牙输出断开时自动暂停；API 23+ 可开启系统桌面歌词（退后台显示）。
- 状态恢复：重新打开应用后恢复播放队列、当前歌曲、进度、播放模式和音量。
- 局域网同步：发现电脑、验证码配对；同步曲目/歌单/评分/收藏/近 30 天播放历史/歌词、目录级封面与全部音频；下载后 SHA-256 校验；电脑删曲后清理手机本地文件；无目录封面时再抽内嵌图；未完成项可自动或手动重试；手机端收藏/评分/歌单/历史/歌词可回写电脑。
- 设置：自动同步、强调色预设、双语歌词布局（上下/并排/仅原文）、桌面歌词（能力检测后显示）、歌词字号；主题跟随系统。

## 目录

| 路径 | 内容 |
|---|---|
| `entry/src/main/ets/entryability/` | 应用入口，初始化数据库与播放器 |
| `ets/model/` | 歌曲、歌单、歌词、播放器状态的数据结构 |
| `ets/db/` | RelationalStore 数据库与各仓储 |
| `ets/service/` | 播放、媒体会话、导入、封面、在线封面下载、歌词、在线歌词搜索、后台任务 |
| `ets/protocol/` | MiniLyrics 在线歌词协议（MBXML、V1 包、搜索客户端） |
| `ets/components/` | 列表行、迷你播放器、封面、歌词面板、侧滑菜单、对话框 |
| `ets/pages/` | 首页、播放页、专辑/艺术家页、歌单页、历史页、队列页、添加到歌单页、歌词搜索页、同步页、设置页 |

## 数据与文件

- 数据库：`music_library.db`（应用沙箱），包含 `tracks`、`playlists`、`playlist_tracks`、`play_history`、`lyrics`、`lyric_search_cache`、`app_state`。
- 手动导入音频：`<filesDir>/music/`。
- 局域网同步音频/封面：`<filesDir>/lan-sync-client/files/`（`*.audio` / `*.jpg`）。
- 导入/内嵌抽取封面：`<filesDir>/covers/`。
- 歌词：SQLite `lyrics` 表（非独立 `.lrc` 文件）。
- 播放队列和进度：`app_state` 表。

## 已知限制

- 电脑端音乐库同步：曲目/歌单/评分/收藏/播放历史/歌词、目录级封面与全量音频已接入（`docs/lan-sync-integration.md`）；手机→电脑支持收藏/评分、歌单（含新建 id 融合）、播放历史与用户导入/在线歌词/偏移回写。不做按专辑/歌单勾选下载；播放队列不同步。
- 多设备接续、远程控电脑、平板/手表协同属于 V4（LocalServer 播控 API 目前默认仅本机绑定）。
- 本地存储管理已提供占用与清理；不提供按曲勾选下载。
- 音频格式能否播放取决于设备系统解码能力，正式发布前需要在目标机型验证 MP3、FLAC、WAV、M4A、OGG。
- 曲库按页加载（每页 200 首），搜索有结果条数上限；“播放全部”会把全部歌曲装入播放队列。
- 浅/深色主题仍跟随系统（播放页用封面主色沉浸）；强调色可在设置中改。桌面歌词依赖 API 23+ 与设备能力。
