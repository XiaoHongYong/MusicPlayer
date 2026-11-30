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
- 曲库：歌曲 / 专辑 / 艺术家 / 歌单 / 收藏 / 最近（最近播放、最近添加）。
- 搜索：歌曲、专辑、艺术家，查询直接走数据库。
- 播放：播放、暂停、上一首、下一首、进度拖动；随机播放和循环模式（列表循环 / 单曲循环 / 顺序播放）是两个独立按钮。音量跟随系统媒体音量。
- 播放队列：下一首播放、追加到队列、上移、下移、移除、清空。
- 歌单：新建、重命名、删除、添加歌曲、移除歌曲、调整顺序。
- 收藏：列表长按菜单收藏，播放页收藏按钮。
- 全屏播放页：封面呼吸、封面主色背景、柔和光晕；左右滑动或点击顶部“正在播放”文字在封面和歌词之间切换；底部播控贴到屏幕最底部。
- 统一侧滑菜单：播放页与媒体库左上角打开，含媒体库、正在播放、同步、设置。
- 启动默认进入正在播放页，并默认显示歌词；封面与歌词可左右滑动或点击顶部文字切换。
- 歌词：沉浸式逐行高亮与上下行淡化、双语歌词、自动滚动、手动滚动后暂停跟随并显示“回到当前”、点击跳转；悬浮工具栏提供在线搜索和偏移滑杆，触摸歌词区域时显示、3 秒无操作后隐藏。
- 在线歌词：切歌后若无歌词则自动搜索，仅当歌手与标题都匹配（匹配分 ≥ 60）时下载；搜索结果缓存 30 天。也可手动搜索（MiniLyrics / `MLProtocol`）。搜索页「搜索」旁有「无歌词」，可清除错误歌词并停止自动搜索。
- 后台播放：AVSession 系统播控、锁屏信息、耳机按键、`AUDIO_PLAYBACK` 后台长任务、音频中断处理。
- 状态恢复：重新打开应用后恢复播放队列、当前歌曲、进度、播放模式和音量。

## 目录

| 路径 | 内容 |
|---|---|
| `entry/src/main/ets/entryability/` | 应用入口，初始化数据库与播放器 |
| `ets/model/` | 歌曲、歌单、歌词、播放器状态的数据结构 |
| `ets/db/` | RelationalStore 数据库与各仓储 |
| `ets/service/` | 播放、媒体会话、导入、封面、歌词、在线歌词搜索、后台任务 |
| `ets/protocol/` | MiniLyrics 在线歌词协议（MBXML、V1 包、搜索客户端） |
| `ets/components/` | 列表行、迷你播放器、封面、歌词面板、侧滑菜单、对话框 |
| `ets/pages/` | 首页、播放页、专辑/艺术家页、歌单页、队列页、添加到歌单页、歌词搜索页、同步页、设置页 |

## 数据与文件

- 数据库：`music_library.db`（应用沙箱），包含 `tracks`、`playlists`、`playlist_tracks`、`play_history`、`lyrics`、`lyric_search_cache`、`app_state`。
- 音频副本：`<filesDir>/music/`。
- 封面缩略图：`<filesDir>/covers/`。
- 播放队列和进度：`app_state` 表。

## 已知限制

- 电脑端媒体库同步：协议与桌面 runtime/FFI 已接入（`docs/lan-sync-integration.md`）；鸿蒙端构建/部署时会自动交叉编译 `liblan_sync`；NAPI 与真机配对逻辑仍在完善中。
- 逐字歌词、系统桌面歌词、AVSession 歌词字段的完整展示属于 V2/V3 增强；V1 已向 AVSession 提供 `lyric` 和当前行 `singleLyricText`。
- 音频格式能否播放取决于设备系统解码能力，正式发布前需要在目标机型验证 MP3、FLAC、WAV、M4A、OGG。
- 曲库按页加载（每页 200 首），搜索有结果条数上限；“播放全部”会把全部歌曲装入播放队列。
- 同步页、设置页目前为占位；主题跟随系统深浅色（播放页使用封面主色的深色呈现）。
