# 沉浸音乐 FoliaPlayer（原生 iOS / iPadOS 版）

Folia 风格的沉浸式歌词音乐播放器，原生 SwiftUI 通用版，iPhone 和 iPad 一套代码。

## 📥 下载 IPA

[![Build Unsigned IPA](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml)

**[⬇️ 下载最新版 FoliaPlayer-unsigned.ipa（Releases）](https://github.com/vipmystyle/FoliaPlayer/releases/latest)**

> 这是**未签名** IPA，不能直接点开安装。可用 TrollStore 安装（永久签名、免 7 天刷新，仅支持部分 iOS 版本），或用 AltStore / Sideloadly 以免费 Apple ID 签名侧载（7 天需刷新），见下方第三步。最低系统 iOS / iPadOS 15。
>
> 如果 Releases 页还没有文件，也可以到 [Actions 构建页](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml) 打开最近一次成功运行，在页面底部 Artifacts 处下载 `FoliaPlayer-unsigned-ipa`。


- **最低系统：iOS / iPadOS 15.0**（这是当前 Xcode 工具链能做到的下限；任何 iOS App 都有最低版本，不存在“完全不受系统版本限制”的 IPA）
- 在线：Apple 曲库搜索（30 秒官方试听）+ Audius 免费全曲 + Deezer 试听，自动匹配 LRCLIB 同步歌词
- 多平台（v1.5.0）：网易云 / QQ（微信扫码，另有 QQ 账号扫码入口但最后一步协议未核实、失败引导微信）/ 酷狗 / Bilibili / TIDAL 扫码登录，YouTube Music / Apple Music / SoundCloud / 咪咕一键官方登录，飞牛 / Navidrome / Jellyfin 自建服务器，全部歌单与收藏分页拉全（详见下方多平台章节）
- 本地：从「文件」导入 mp3 / m4a / wav / flac 等音频和同名 `.lrc` 歌词，复制到 App 内持久保存，自动读封面/歌名/歌手
- 全屏沉浸歌词：封面氛围背景，三种主题（流光滚动 / 焦点大字 / 卡拉OK），点歌词行跳转，歌词偏移可调
- 后台播放、锁屏信息与控制（播放/暂停/上下首/进度）、队列、随机、循环（关/列表/单曲）、倍速、收藏、最近播放
- iPad 大屏布局：搜索结果自适应网格；播放页左封面右歌词双栏
- 发现（v1.4.0，网易云先行）：每日推荐 / 私人 FM（队尾自动补歌、跳过换歌；暂不支持「不喜欢」反馈，QQ / 酷狗推荐未核实暂不提供）
- 账号同步写操作（v1.5.0，网易云 / QQ 音乐，需扫码登录）：平台红心同步到「我喜欢」、长按加歌到自建歌单、自建歌单内移除歌曲、新建 / 删除歌单（删除二次确认）；本地收藏（只存本机）与平台红心（同步到账号）是两回事，互不影响
- 逐字歌词（v1.5.0）：酷狗 KRC / 网易云 yrc 当前行逐字着色，无逐字数据回退行级（网易 yrc 匿名可能不下发；QQ QRC 因非标准加密暂行级）
- 歌词流水线/Archive 扩展/网络电台（v1.7.0）：AMLL TTML + LRCLIB 逐字歌词与磁盘缓存、Folia 式歌词景深动效（参考 folia-major，AGPL-3.0）；Archive 新增 78 转老唱片等白名单集合；Radio Browser 5 万+ 电台直播（分类/搜索/收藏）
- 图标与在线歌词修复（v1.6.2）：桌面图标恢复显示；免费源/自定义源/聚合搜索歌曲按歌名+歌手匹配同步歌词（逐字优先），无歌词明确提示
- 本地文件内嵌 SYLT 逐字歌词（v1.6.1）：mp3 等 ID3v2 内嵌同步歌词自动逐字显示，无需同名 .lrc；修复异常超大时长崩溃
- 免费音源与聚合搜索（v1.6.0）：4 个内置免费音源（Openverse/Jamendo、Internet Archive Netlabels、ccMixter、Wikimedia Commons，CC 授权逐曲署名）+ 5sing 音源（免登录搜歌播放，登录看收藏/关注/音乐盒）+ 自定义音源（声明式配置、导入/导出）+「在线」页聚合搜索默认搜全部已添加音源（可单独开关）；新图标；设置页 GitHub 仓库链接
- 队列编辑与歌单增强（v1.4.0）：队列删除 / 拖动排序 / 清空，在歌曲列表（在线搜索、本地、收藏、平台歌单等）长按歌曲下一首播放 / 加入队列 / 收藏 / 分享；歌单播放全部 / 随机播放，平台歌单页另支持内搜索 / 下拉刷新（导入歌单详情暂不支持）；搜索历史（本机 20 条）；播放页睡眠定时（含播完本曲停止与剩余时间）、AirPlay、5 段自定义均衡器

> ℹ️ 当前版本 **v1.7.0**。v1.0 已在 GitHub Actions 成功构建并发布 IPA（已实机下载验证）；后续版本同样由 Actions 编译并自动发布到 Releases。

## 🎧 多平台（v1.5.0：扫码 / 一键授权，全部歌单，网易 / QQ 可同步写操作）

**最简单的用法**：打开 App →「平台」页 → 点平台 →「扫码登录」→ 用另一台设备上的平台 App 扫码确认 → 你的个人歌单和收藏自动出现，点歌直接播放。音质、均衡器等在「设置」页里选。

| 平台 | 登录方式 | 个人歌单 / 收藏 | 播放 |
| --- | --- | --- | --- |
| 网易云音乐 | ✅ 扫码登录 | ✅ 歌单 + 我喜欢的音乐 + 每日推荐 / 私人 FM + 红心同步 / 加歌 / 建删歌单 | 按账号权益（标准/高品质/无损） |
| QQ 音乐 | ✅ 微信扫码登录（QQ 账号扫码入口实验性，最后一步未核实） | ✅ 歌单 + 我喜欢 + 收藏歌单 + 红心同步 / 加歌 / 建删歌单 | 按账号权益（标准/高品质/无损） |
| 酷狗音乐 | ✅ 扫码登录 | ✅ 歌单与收藏 | 按账号权益（标准/高品质/无损） |
| Bilibili | ✅ 扫码登录 | ✅ 我的收藏夹 + 收藏的收藏夹 | 收藏视频音频（最高码率） |
| TIDAL | ✅ 扫码登录（设备码） | ✅ 全部歌单 + 收藏 + 我喜欢 | 按账号权益（无损/高品质/标准） |
| YouTube Music | 一键官方网页登录（无第三方扫码） | ✅ 全部歌单 + 喜欢的歌曲 | 按账号权益，取不到跨平台匹配 |
| Apple Music | 一键官方网页登录（无扫码） | ✅ 全部个人歌单 | 跨平台匹配（FairPlay 保护无法直播） |
| SoundCloud | 一键官方网页登录（无扫码） | ✅ 全部歌单 + 收藏 + 喜欢 | AAC 按权益（Go+） |
| 咪咕音乐 | 一键官方网页登录 | ✅ 个人歌单与收藏（接口未公开） | 按账号权益音质 |
| Navidrome / Subsonic | 服务器地址 + 账号密码 | ✅ 歌单 + 收藏 | 全曲（音质可选） |
| 飞牛音乐 | FN ID / NAS 地址 + 账号密码 | ✅ 歌单 + 红心 | 原始文件全曲 |
| Jellyfin | 服务器地址 + 账号密码 | ✅ 歌单 + 收藏 | 全曲（音质可选） |
| Spotify | 官方授权（高级设置填 Client ID） | ✅ 歌单 + 收藏歌曲 | 试听 / 跨平台匹配 / 跳回 Spotify |
| Deezer | 无需账号（开发者注册已关闭） | — | 搜索 + 30 秒官方试听（音质固定） |
| Audius | 无需账号 | — | 免费全曲 |
| 汽水 / 波点音乐 | 协议受限暂无真扫码（如实标注） | 手动导入 | 跨平台匹配 |
| 本地音乐 | 本地页导入文件 | 本地曲库 | 全曲 |
| Openverse / Archive / ccMixter / Wikimedia | 无需账号（内置免费音源） | — | CC 授权免费全曲，逐曲署名 |
| 5sing 原创音乐 | 免登录可听；官方页登录看收藏/关注/音乐盒 | 收藏歌单 / 音乐盒 | 免费全曲（按平台返回地址） |
| 自定义音源 | 用户自填搜索接口配置 | — | 按配置搜索播放，参与聚合搜索 |

### 使用说明（小白版）

- **扫码登录**：二维码在 App 内本地生成。请用**另一台设备**上的平台 App 扫码；只有一台设备时，可点「分享二维码」保存图片，再到平台 App 里找「识别相册二维码」（视平台是否支持）。二维码过期点一下即可刷新。
- **QQ 音乐扫码**：推荐微信扫码，打开微信扫一扫确认即可；也可切换 QQ 账号扫码，但其最后一步协议尚未核实，可能无法完成登录，失败时请改用微信扫码（不保证可用）。用 QQ 音乐 App 扫码依赖 MQTT 与设备指纹，第三方 App 做不了，故不提供。若微信绑定账号与 QQ 账号未绑定，看到的歌单和会员以微信绑定账号为准。
- **本地收藏 vs 平台红心**：爱心按钮是收藏到本地（只存这台设备）；播放页圆圈爱心与长按菜单「平台红心」会同步到网易云 / QQ 音乐账号的「我喜欢」。长按歌曲还可「添加到歌单」；平台页可新建歌单，自建歌单长按 / 左滑可删除（二次确认，收藏的歌单与「我喜欢」不能删）。
- **逐字歌词**：酷狗（KRC）/ 网易云（yrc）歌曲当前行逐字着色；网易 yrc 匿名请求可能不下发、QQ QRC 为非标准加密暂无法解密，这两种情况自动回退行级歌词。
- **音质**：「设置 → 音质」可分别选 Wi-Fi / 移动网络档位（自动 / 标准 / 高品质 / 无损）。实际能播多高取决于你的账号权益，没有权益会自动降档并提示。
- **音质优化**：「设置」里有均衡器预设（流行 / 摇滚 / 人声 / 低音增强等）、响度均衡、切歌淡入淡出，全部在本机处理。
- **隐私**：不收集任何手机个人信息；无广告/统计/追踪，不申请通讯录/相册/位置/麦克风权限；没有开发者服务器，App 直连你选择的平台；登录信息只存本机钥匙串，「设置」里可一键清除全部登录数据。
- **Navidrome / Jellyfin**：填自建服务器地址（如 `https://music.example.com`）、用户名、密码，点连接/登录即可。
- **一键官方登录**：YouTube Music / Apple Music / SoundCloud / 咪咕没有给第三方 App 的扫码授权（参考的 Folia 对 YouTube Music 也是网页登录），点平台后在官方页面登录一次即可，密码不经过 App。Spotify 官方授权需自备 Client ID（高级设置）。

> 如实说明：网易云 / QQ / 酷狗 / Bilibili 无面向第三方的官方扫码开放接口，本 App 按平台公开协议直连实现，接口可能随平台改版失效或触发风控；播放严格按账号自身权益，不破解会员、不提供下载。版本更新说明见 [CHANGELOG.md](CHANGELOG.md)。

## 目录结构

```
（仓库根目录）
├── .github/workflows/build-ipa.yml   # 云端编译未签名 IPA 的工作流
└── FoliaPlayer/
    ├── project.yml                   # XcodeGen 配置（生成 .xcodeproj 用）
    ├── README.md
    └── FoliaPlayer/                  # SwiftUI 源码 + Info.plist + Assets
```

## 第一步：上传到 GitHub

1. 在 github.com 新建一个仓库（Public 或 Private 都可以；Public 仓库的 macOS Actions 分钟数免费）。
2. 解压 `FoliaPlayer-iOS.zip`，把解压出的**全部内容**（包含 `.github` 文件夹和 `FoliaPlayer` 文件夹）上传到仓库根目录：
   - 网页上传：仓库页面 → `Add file` → `Upload files`，把文件拖进去提交。注意 `.github` 是隐藏文件夹，拖拽时确认它也被传上去了；如果网页上传漏掉它，可以单独新建文件 `.github/workflows/build-ipa.yml` 并粘贴内容。
   - 或用 git：`git init && git add . && git commit -m "FoliaPlayer" && git push`。
3. 推送到 `main` 分支后，工作流会自动开始构建。

## 第二步：运行 Actions 下载未签名 IPA

1. 打开仓库的 **Actions** 标签页，找到 **Build Unsigned IPA** 工作流。
2. 如果没有自动运行，点 **Run workflow** 手动触发。
3. 等构建变绿（一般几分钟），点进这次运行记录，在页面底部 **Artifacts** 处下载 `FoliaPlayer-unsigned-ipa`。
4. 解压下载的 zip，得到 `FoliaPlayer-unsigned.ipa`。这是**未签名** IPA，不能直接点开安装，需要下一步侧载签名。

## 第三步：用 AltStore / Sideloadly 安装（免费 Apple ID）

未签名 IPA 必须用你自己的 Apple ID 签名后才能装到设备上，二选一：

### 方式 A：Sideloadly（电脑操作，简单）

1. 电脑安装 [Sideloadly](https://sideloadly.io/)（Windows / macOS），iPhone/iPad 用数据线连电脑并信任。
2. 把 `FoliaPlayer-unsigned.ipa` 拖进 Sideloadly，输入你的 Apple ID，点 Start。
3. 首次安装后，在设备上打开「设置 → 通用 → VPN 与设备管理」，信任你的 Apple ID 开发者证书。
4. 回到主屏幕打开「沉浸音乐」即可。

### 方式 B：AltStore（设备上管理，适合长期刷新）

1. 按 [altstore.io](https://altstore.io/) 说明在电脑装 AltServer，并把 AltStore 装到设备上（需要同一 Wi-Fi 或数据线）。
2. 把 IPA 传到设备（隔空投送 / 文件 App），在 AltStore 里 `My Apps → +` 选择该 IPA 安装。
3. 同样需要在「设置 → 通用 → VPN 与设备管理」里信任证书。

## 7 天过期与刷新（免费签名的固有限制）

- 免费 Apple ID 签名的 App **7 天后过期**，过期后打不开（数据还在，刷新后恢复）。

### 方式 C：TrollStore（永久签名，免 7 天刷新）

如果你的设备已安装 TrollStore，可直接用 TrollStore 打开 `FoliaPlayer-unsigned.ipa` 安装，永久签名、无需 7 天刷新。注意 TrollStore 仅支持部分 iOS 版本（如 15.0–16.6.1 及 17.0 等），以 TrollStore 官方说明为准；不支持的系统请用上面的 AltStore / Sideloadly 方式。

- 刷新方法：Sideloadly 重新拖一次 IPA 安装覆盖即可；AltStore 在同一 Wi-Fi 下打开会自动/手动 Refresh 续期。
- 免费账号同时最多侧载 3 个 App。
- 如果以后有付费 Apple Developer 账号（$99/年），可以改走正式签名/TestFlight，1 年有效、不用每周刷新。

## 本地用 Xcode 打开（可选，有 Mac 时）

```bash
brew install xcodegen
cd FoliaPlayer
xcodegen generate
open FoliaPlayer.xcodeproj
```

在 Xcode 里选择你的 Personal Team 签名后即可真机运行调试。

## 说明

- 登录后按账号自身权益播放各平台的个人歌单与收藏；Apple / Deezer 为 30 秒官方试听，Audius 为免费全曲，本地文件与 Navidrome/Jellyfin 为全曲。不破解会员、不提供下载、不收集个人信息。
- Audius 为免费全曲源，曲库以独立音乐人作品为主。
- 歌词来自 LRCLIB 公共 API，个别歌曲可能匹配不到。
