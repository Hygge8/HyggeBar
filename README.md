<p align="center">
  <img src="Assets/HyggeBar.png" width="140" height="140" alt="HyggeBar 图标">
</p>
<h1 align="center">HyggeBar</h1>
<p align="center">网易云音乐一播放，MacBook Pro 的 Touch Bar 就显示同步歌词和播放控制。</p>

## 使用

打开网易云音乐，播放一首在线歌曲。Touch Bar 会显示封面、上一首、播放或暂停、下一首、当前歌词和进度。长句会横向滚动。暂停约 12 秒后收起，继续播放时自动展开。

点击菜单栏的彩色 **H** 图标可以看到当前歌曲、歌词来源和已确认的歌曲 ID。在线匹配默认开启。无需安装 LyricsX、MTMR 或其他播放器。

| 菜单 | 功能 |
| --- | --- |
| 按网易云歌曲 ID 获取歌词 | 在线获取当前歌曲的时间轴和文本。关闭后取消请求、清空内存缓存、只读本地歌词 |
| 有译文时优先显示译文 | 按原词时间戳对齐，缺少对应译文时保留原文 |
| 桌面悬浮歌词、菜单栏显示歌词 | 独立开关，桌面字幕不拦截鼠标点击 |
| 歌词时间 | 提前或延后 0.5 秒，切歌重置 |
| 重新匹配当前歌曲 | 重新验证 ID 并刷新歌词 |
| 实时频谱 | 在播放时开启八频段分析，系统可能请求音频访问权限。收起或换播放器时关闭 |
| 同时支持 Apple Music 和 Spotify | 这两个播放器使用本地歌词，默认关闭 |

## 安装

需要带内置 Touch Bar 的 Mac、macOS 14.4 或更新版本，以及 Xcode Command Line Tools。已在 macOS 14.8.3、15.8.5 和网易云音乐 Mac 3.1.15 上验证。使用了非公开的 MediaRemote、Touch Bar 接口和客户端本地文件格式，系统或客户端升级可能影响兼容性。

```sh
git clone https://github.com/Hygge8/HyggeBar.git
cd HyggeBar
bash install.sh
```

安装脚本运行测试并编译应用，安装到 `~/Applications/HyggeBar.app`，用 LaunchAgent 设置登录启动。只想编译和运行离线测试时执行 `bash build.sh`。建议只启用一个自动展开 Touch Bar 的工具。

## 系统升级后没有歌词

0.2.1 增加了网易云兼容模式。如果系统无法返回播放信息，HyggeBar 会自动切换，菜单栏会标明「兼容模式」。更新后重新运行 `bash install.sh` 即可，安装脚本会关闭同一安装路径的旧进程并重新启动。

兼容模式只处理网易云在线播放。它从唯一的可读缓存文件名识别歌曲 ID，查询本地曲库中对应的曲目和开播时间，用 Core Audio 判断播放器是否输出声音，并根据读取位置变化估算拖动进度。不会打开音乐文件或采集声音，不需要为歌词授权音频录制。遇到多个候选或暂时无法确认时会等待，避免显示预加载曲目的歌词。

兼容模式使用音符代替封面。拖动进度、倍速或缓冲可能产生时间误差，可用「歌词时间」微调。Apple Music、Spotify 和本地文件仍依赖系统播放信息。

## 如何避免错配

1. 优先通过系统播放信息确认播放器和曲目。某些版本的系统标识是 UUID，无法直接当作歌曲 ID。
2. 在网易云进程当前打开的播放缓存文件名中提取数字 ID。没有缓存候选时，可尝试播放器明确给出的纯数字标识。只读查询客户端本地 SQLite 中对应 ID 的记录。
3. 核对歌名、歌手、可用的专辑信息和时长（允许 2 秒偏差）。多个候选同时匹配时不猜测，不根据歌名搜索，也不直接取最近的历史记录。
4. 仅当 ID 唯一且验证通过，才通过 HTTPS 向 `music.163.com/api/song/lyric` 请求该 ID 的歌词。按照播放进度和时间戳选行，切歌时取消旧请求，旧响应不会覆盖新歌。
5. 没有可验证的 ID、遇到网络错误或没有同步歌词时，回退到本地文件，再显示歌曲信息。网络请求失败后会重试。下载歌曲、云盘曲目和部分多歌手版本可能无法确认 ID。

### 本地歌词

支持 `~/Music/LyricsX/歌名 - 歌手.lrc` 和同名 `.lrcx`，文件名中的斜杠用下划线代替。支持 UTF-8、多时间戳和 offset。文件带有歌名、歌手、时长标签时会做校验。缺少标签的同名文件仍可能属于其他版本。

用「为当前歌曲导入歌词…」可手动选择文件，当前播放优先使用导入结果。已有同名 .lrc 时会提示确认替换。再次播放时恢复在线优先。

## 隐私与限制

- 仅向网易云歌词接口发送歌曲 ID 和固定参数，无需账号或登录 Cookie。在线歌词只在进程内存中短暂缓存，最多 32 首。应用不下载音频，不上传本地曲库、播放历史或音频。
- 频谱默认关闭。开启后只分析当前播放器进程的输出，不使用麦克风、不录制文件。独立音频辅助进程可能导致没有频谱信号。
- 歌词和封面由各自的服务或用户提供。仓库不附带歌曲、歌词或封面。第三方接口的可用性可能变化。

## 停用

运行 `launchctl bootout gui/$(id -u)/local.hyggebar` 后，移走 `~/Library/LaunchAgents/local.hyggebar.plist` 和 `~/Applications/HyggeBar.app`。本地歌词目录独立保留。

## 设计参考

感谢 [MuseBar](https://github.com/planecore/MuseBar) 的封面和播放控制思路、[VutronMusic](https://github.com/stark81/VutronMusic) 的多位置歌词、[TouchBar Lyrics](https://github.com/ShiyangZheng/touchbar-lyrics) 的滚动与桌面显示、[Touch Bar Visualizer](https://github.com/supersimple33/Touch-Bar-Visualizer) 的频谱、[MTMR-2 / TB4NC](https://github.com/MWXGOD/TB4NC) 的网易云常驻控制，以及 [LyricsX](https://github.com/ddddxxx/LyricsX) 的歌词文件和时间调整方案。HyggeBar 独立实现这些交互，不捆绑上述软件。
