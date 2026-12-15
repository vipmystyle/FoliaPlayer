# 更新日志

## v1.1.0 — 多平台版（2026-12-15）

沉浸式歌词音乐播放器迎来多平台更新：新增「平台」页，聚合 16 个音乐平台，并打通个人歌单与收藏。

## ✨ 新功能

- **全新 App 图标**：深靛蓝→紫→品红渐变底，七根发光的歌词声波柱（青→紫→粉→琥珀），无文字，适配 iOS 圆角遮罩。
- **新增「平台」页**：网易云音乐、QQ 音乐、酷狗音乐、咪咕音乐、汽水音乐、Bilibili、YouTube Music、Spotify、Apple Music、Deezer、SoundCloud、TIDAL、Navidrome/Subsonic、Jellyfin、Audius、本地音乐，每个平台都如实标注接入方式。
- **Navidrome / Subsonic 真接入**：填自建服务器地址与账号，即可浏览个人歌单与收藏（Starred），全曲播放、封面、同步歌词。密码只存本机钥匙串，令牌方式登录。
- **Jellyfin 真接入**：填自建服务器地址与账号，浏览歌单与收藏歌曲，全曲播放。密码与令牌只存本机钥匙串。
- **Spotify 官方接入**：填你自己的 Client ID，OAuth（PKCE）登录后读取个人歌单与收藏歌曲；有试听的直接播，没有试听的自动跨平台匹配，或一键跳回 Spotify。
- **YouTube / YouTube Music 接入**：用你自己的 YouTube Data API Key 导入公开播放列表；填 OAuth 令牌可读「我的播放列表」。点歌自动跨平台匹配，或跳回 YouTube Music。
- **Deezer 搜索**：公开搜索 + 30 秒试听，无需账号。
- **公开歌单导入**：粘贴网易云 / QQ / 酷狗 / 咪咕公开歌单链接或 Bilibili 公开收藏夹链接，导入完整曲目列表并保存在本机；接口读不到时可用手动粘贴曲目列表兜底（汽水 / SoundCloud / TIDAL 亦可用手动导入）。
- **跨平台匹配播放**：导入歌单、Spotify、YouTube 中没有直链的歌曲，点播时自动匹配 Apple 30 秒试听或 Audius 全曲，并显示匹配状态；匹配不到会给出明确提示。
- **凭证安全**：所有密码、令牌、Client ID、API Key 只存 iOS 钥匙串，不落明文文件。

## ⚠️ 如实说明（限制）

- 网易云 / QQ / 酷狗 / 咪咕 / 汽水没有面向个人的官方开放 API，本版不登录这些平台账号、不保存 Cookie、不抓取会员音频；个人收藏歌单请先在原平台设为公开并分享链接再导入。
- YouTube Music 没有官方 API，本版使用 YouTube Data API v3（YouTube Music 歌单与 YouTube 播放列表互通），需要你自己的 Google Cloud 凭证。
- Spotify 需要你自己的开发者应用 Client ID，且官方 API 只提供列表与部分 30 秒试听，完整播放请跳回 Spotify。
- 跨平台匹配依赖 Apple / Audius 曲库，个别歌曲可能匹配不到或匹配到不同版本。

## ⬆️ 升级说明

- 最低系统仍为 iOS / iPadOS 15，覆盖安装即可，本地音乐、收藏、最近播放数据保留。
- 免费 Apple ID 侧载签名 7 天过期，过期后重新签名安装即可，数据不丢。
- 未签名 IPA 仍需用 AltStore / Sideloadly 以你的 Apple ID 签名安装，下载见仓库主页「下载 IPA」。

---

## v1.0.0 — 首个原生版（2026-12-15）

- Folia 风格沉浸式歌词播放器原生 SwiftUI 通用版，iPhone / iPad 一套代码，最低 iOS / iPadOS 15。
- 在线：Apple 曲库搜索（30 秒官方试听）+ Audius 免费全曲，自动匹配 LRCLIB 同步歌词。
- 本地：从「文件」导入音频与同名 `.lrc` 歌词，自动读取封面 / 歌名 / 歌手，持久保存。
- 全屏沉浸歌词：封面氛围背景、三种主题（流光滚动 / 焦点大字 / 卡拉OK）、点歌词行跳转、歌词偏移可调。
- 后台播放、锁屏信息与控制、队列、随机、循环、倍速、收藏、最近播放。
- iPad 大屏布局：搜索结果自适应网格，播放页左封面右歌词双栏。
- 通过 GitHub Actions 在 macOS 上编译未签名 IPA 并自动发布到 Releases，用 AltStore / Sideloadly 免费签名侧载（7 天刷新）。
