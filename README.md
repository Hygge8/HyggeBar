# HyggeBar

在带 Touch Bar 的 Mac 上播放网易云音乐时，自动展开封面、上一首、播放或暂停、下一首、逐行歌词和进度条。暂停约 12 秒后收起。点击菜单栏的圆形波形图标，可手动收起或重新显示。

## 安装

需要 macOS 14.4 或更新版本和 Xcode Command Line Tools。在项目目录运行 `bash install.sh`，脚本先运行测试，再安装到 `~/Applications/HyggeBar.app` 并设置登录启动。仅编译和测试可运行 `bash build.sh`。

开发环境为 macOS 14.8.3。依赖非公开的 MediaRemote 和 Touch Bar 接口，系统升级可能影响功能。建议只运行一个自动展开 Touch Bar 的工具。

## 歌词

- 默认读取 `~/Music/LyricsX/歌名 - 歌手.lrc`，其次读取同名 .lrcx。每两秒检查文件，支持 UTF-8、多时间戳和 offset。文件名中的 / 替换为下划线。
- 曲目播放时，用菜单「为当前歌曲导入歌词…」选择自己的同步歌词。已有同名 .lrc 时提示是否替换。菜单「歌词时间」可以每次提前或延后半秒，切歌重置。
- 如果文件包含歌名、歌手或时长，应用会检查这些字段。时长相差大于五秒会拒绝使用。缺少标签时只能依靠文件名与导入选择。没有匹配文件时显示歌名与歌手。
- 应用不联网搜词。LyricsX 可能到切歌后才保存文件，第一次播放可能没有歌词。

## 可选功能

- 在菜单中启用 Apple Music 和 Spotify 支持。默认仅响应网易云音乐。封面依赖播放器提供的图片数据。
- 播放中点击「实时频谱」启用八个频段的实时分析，可能需要允许系统音频访问。只分析当前播放器进程，不访问麦克风，不写入音频文件。收起或切换播放器后关闭。播放器使用独立音频辅助进程时可能没有信号。

## 停用

运行 `launchctl bootout gui/$(id -u)/local.hyggebar`，然后移走 `~/Library/LaunchAgents/local.hyggebar.plist` 和 `~/Applications/HyggeBar.app`。歌词文件独立保留。

## 设计参考

[MuseBar](https://github.com/planecore/MuseBar)、[VutronMusic](https://github.com/stark81/VutronMusic)、[TouchBar Lyrics](https://github.com/ShiyangZheng/touchbar-lyrics)、[Touch Bar Visualizer](https://github.com/supersimple33/Touch-Bar-Visualizer) 和 [TB4NC](https://github.com/MWXGOD/TB4NC)。本项目独立实现，不打包第三方播放器。
