# 沉浸音乐 FoliaPlayer（原生 iOS / iPadOS 版）

Folia 风格的沉浸式歌词音乐播放器，原生 SwiftUI 通用版，iPhone 和 iPad 一套代码。

## 📥 下载 IPA

[![Build Unsigned IPA](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml)

**[⬇️ 下载最新版 FoliaPlayer-unsigned.ipa（Releases）](https://github.com/vipmystyle/FoliaPlayer/releases/latest)**

> 这是**未签名** IPA，不能直接点开安装。请用 AltStore / Sideloadly 以你的免费 Apple ID 签名侧载（见下方第三步），免费签名 7 天过期需刷新。最低系统 iOS / iPadOS 15。
>
> 如果 Releases 页还没有文件，也可以到 [Actions 构建页](https://github.com/vipmystyle/FoliaPlayer/actions/workflows/build-ipa.yml) 打开最近一次成功运行，在页面底部 Artifacts 处下载 `FoliaPlayer-unsigned-ipa`。


- **最低系统：iOS / iPadOS 15.0**（这是当前 Xcode 工具链能做到的下限；任何 iOS App 都有最低版本，不存在“完全不受系统版本限制”的 IPA）
- 在线：Apple 曲库搜索（30 秒官方试听）+ Audius 免费全曲，自动匹配 LRCLIB 同步歌词
- 本地：从「文件」导入 mp3 / m4a / wav / flac 等音频和同名 `.lrc` 歌词，复制到 App 内持久保存，自动读封面/歌名/歌手
- 全屏沉浸歌词：封面氛围背景，三种主题（流光滚动 / 焦点大字 / 卡拉OK），点歌词行跳转，歌词偏移可调
- 后台播放、锁屏信息与控制（播放/暂停/上下首/进度）、队列、随机、循环（关/列表/单曲）、倍速、收藏、最近播放
- iPad 大屏布局：搜索结果自适应网格；播放页左封面右歌词双栏

> ⚠️ 如实说明：本项目在 Linux 环境编写，**未经本地 Xcode 编译验证**。首次在 GitHub Actions 构建如果报错，把 Actions 的红色日志发回给 Muse，即可按日志修复。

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

- 在线中文歌为 Apple 30 秒官方试听 + 全屏同步歌词；完整版请导入自己的本地文件。未接入网易云/QQ 音乐等非官方源（版权与稳定性原因）。
- Audius 为免费全曲源，曲库以独立音乐人作品为主。
- 歌词来自 LRCLIB 公共 API，个别歌曲可能匹配不到。
