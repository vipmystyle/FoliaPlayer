# 沉浸音乐 FoliaPlayer（原生 iOS / iPadOS 版）

Folia 风格的沉浸式歌词音乐播放器，原生 SwiftUI 通用版，iPhone 和 iPad 一套代码。

## 📥 下载 IPA

[![Build Unsigned IPA](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml)

**[⬇️ 下载最新版 FoliaPlayer-unsigned.ipa（Releases）](https://github.com/vipmystyle/FoliaPlayer/releases/latest)**

> 这是**未签名** IPA，不能直接点开安装。请用 AltStore / Sideloadly 以你的免费 Apple ID 签名侧载（见下方第三步），免费签名 7 天过期需刷新。最低系统 iOS / iPadOS 15。
>
> 如果 Releases 页还没有文件，也可以到 [Actions 构建页](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml) 打开最近一次成功运行，在页面底部 Artifacts 处下载 `FoliaPlayer-unsigned-ipa`。


- **最低系统：iOS / iPadOS 15.0**（这是当前 Xcode 工具链能做到的下限；任何 iOS App 都有最低版本，不存在“完全不受系统版本限制”的 IPA）
- 在线：Apple 曲库搜索（30 秒官方试听）+ Audius 免费全曲 + Deezer 试听，自动匹配 LRCLIB 同步歌词
- 多平台（v1.1.0）：「平台」页聚合 16 个平台——Navidrome/Jellyfin 自建服务器全曲、Spotify/YouTube 个人歌单与收藏、网易云/QQ/酷狗/咪咕/Bilibili 公开歌单导入跨平台匹配播放（详见下方多平台章节）
- 本地：从「文件」导入 mp3 / m4a / wav / flac 等音频和同名 `.lrc` 歌词，复制到 App 内持久保存，自动读封面/歌名/歌手
- 全屏沉浸歌词：封面氛围背景，三种主题（流光滚动 / 焦点大字 / 卡拉OK），点歌词行跳转，歌词偏移可调
- 后台播放、锁屏信息与控制（播放/暂停/上下首/进度）、队列、随机、循环（关/列表/单曲）、倍速、收藏、最近播放
- iPad 大屏布局：搜索结果自适应网格；播放页左封面右歌词双栏

> ℹ️ 当前版本 **v1.1.0**。v1.0 已在 GitHub Actions 成功构建并发布 IPA（已实机下载验证）；后续版本同样由 Actions 编译并自动发布到 Releases。

## 🎧 多平台（v1.1.0 新增「平台」页）

聚合 16 个平台：网易云音乐、QQ 音乐、酷狗音乐、咪咕音乐、汽水音乐、Bilibili、YouTube Music、Spotify、Apple Music、Deezer、SoundCloud、TIDAL、Navidrome/Subsonic、Jellyfin、Audius、本地音乐。每个平台的接入方式在 App 内如实标注，汇总如下：

| 平台 | 接入方式 | 个人歌单 / 收藏 | 播放 |
| --- | --- | --- | --- |
| Navidrome / Subsonic | 填自建服务器地址 + 账号 | ✅ 歌单 + 收藏（Starred） | 全曲 |
| Jellyfin | 填自建服务器地址 + 账号 | ✅ 歌单 + 收藏 | 全曲 |
| Spotify | 填你自己的 Client ID，OAuth 登录 | ✅ 歌单 + 收藏歌曲 | 试听 / 跨平台匹配 / 跳回 Spotify |
| YouTube Music | 你自己的 YouTube Data API Key（+ 可选 OAuth 令牌） | ✅ 公开歌单导入；OAuth 可读我的播放列表 | 跨平台匹配 / 跳回 YouTube Music |
| Deezer | 无需账号 | — | 搜索 + 30 秒试听 |
| Apple Music | 已接入（在线页） | — | 30 秒官方试听 |
| Audius | 已接入（在线页） | — | 免费全曲 |
| 网易云 / QQ / 酷狗 / 咪咕 | 粘贴公开歌单链接导入 | 公开歌单（个人收藏需先设为公开分享） | 跨平台匹配 |
| Bilibili | 粘贴公开收藏夹链接导入 | 公开收藏夹 | 跨平台匹配 / 跳回 B 站 |
| 汽水 / SoundCloud / TIDAL | 手动粘贴曲目列表导入 | 手动 | 跨平台匹配 |
| 本地音乐 | 本地页导入文件 | 本地曲库 | 全曲 |

### 各平台配置方法

- **Navidrome / Subsonic**：平台页 → Navidrome / Subsonic，填服务器地址（如 `https://music.example.com`）、用户名、密码，点「保存并连接」。密码只存本机钥匙串，令牌方式登录。
- **Jellyfin**：平台页 → Jellyfin，填服务器地址、用户名、密码，点「保存并登录」。
- **Spotify**：先在 [developer.spotify.com](https://developer.spotify.com) 建一个应用，Redirect URI 填 `foliaplayer://spotify-callback`；然后在 App 平台页 → Spotify 填 Client ID 并登录。
- **YouTube Music**：YouTube Music 没有官方 API，需在 Google Cloud 控制台启用 YouTube Data API v3 并创建 API Key，填到平台页 → YouTube Music 后即可导入公开歌单；读「我的播放列表」还需 OAuth 令牌。
- **网易云 / QQ / 酷狗 / 咪咕 / Bilibili**：在原平台把歌单（收藏夹）设为公开并复制分享链接，到平台页对应平台粘贴导入。读不到时可用手动粘贴曲目列表（每行「歌名 - 歌手」）兜底。
- 所有密码、令牌、Client ID、API Key 只保存在 iOS 钥匙串，不写入明文文件。

> 说明：网易云 / QQ 等平台没有面向个人的官方开放 API，本 App 不登录这些平台账号、不保存 Cookie、不抓取会员音频；导入的曲目通过跨平台匹配（Apple 试听 / Audius 全曲 / 本地文件）播放。版本更新说明见 [CHANGELOG.md](CHANGELOG.md)。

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

- 在线中文歌为 Apple 30 秒官方试听 + 全屏同步歌词；完整版请导入自己的本地文件，或用 Navidrome/Jellyfin 自建服务器全曲播放。网易云/QQ 等无官方个人 API，只做公开歌单导入 + 跨平台匹配，不登录账号、不抓会员音频（版权与稳定性原因）。
- Audius 为免费全曲源，曲库以独立音乐人作品为主。
- 歌词来自 LRCLIB 公共 API，个别歌曲可能匹配不到。
