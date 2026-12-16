import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var importedStore: ImportedPlaylistStore
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var network = NetworkMonitor.shared

    @State private var confirmClearLogin = false
    @State private var confirmClearImported = false
    @State private var confirmClearFavorites = false
    @State private var cacheText = "计算中…"
    @State private var refreshToken = 0
    @State private var copiedGitHub = false
    @Environment(\.openURL) private var openURL

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String  ?? "8"
        return "v\(version)（\(build)）"
    }

    var body: some View {
        NavigationView {
            List {
                headerSection
                accountSection
                qualitySection
                enhancementSection
                playbackSection
                lyricsSection
                appearanceSection
                storageSection
                privacySection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .onAppear { updateCacheText() }
            .id(refreshToken)
        }
        .navigationViewStyle(.stack)
    }

    // MARK: 头部（应用图标）

    private var headerSection: some View {
        Section {
            HStack(spacing: 16) {
                AppIconView(size: 68)
                VStack(alignment: .leading, spacing: 4) {
                    Text("沉浸音乐 FoliaPlayer")
                        .font(.headline)
                    Text("扫码登录各平台 · 个人歌单与收藏 · 沉浸歌词")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(appVersion)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: 账号管理

    private var accountSection: some View {
        Section("平台账号") {
            ForEach([PlatformKind.netease, .qq, .kugou, .bilibili, .tidal, .youtubeMusic,
                     .appleMusic, .soundcloud, .migu, .fivesing, .spotify,
                     .navidrome, .jellyfin, .fnmusic], id: \.id) { kind in
                HStack {
                    Label(kind.name, systemImage: kind.icon)
                    Spacer()
                    Text(accountStatus(kind))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if isLoggedIn(kind) {
                        Button("退出") { logout(kind) }
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            Text("登录和退出都在「平台」页操作。退出后会删除这台设备上保存的该平台登录信息。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func isLoggedIn(_ kind: PlatformKind) -> Bool {
        switch kind {
        case .spotify: return SpotifyService.isLoggedIn
        case .youtubeMusic: return YouTubeMusicService.isLoggedIn
        case .appleMusic: return AppleMusicWebService.isLoggedIn
        case .soundcloud: return SoundCloudService.isLoggedIn
        case .migu: return MiguService.isLoggedIn
        case .fivesing: return FiveSingService.isLoggedIn
        case .tidal: return TidalService.isLoggedIn
        case .fnmusic: return FnMusicService.isLoggedIn
        case .navidrome: return SubsonicService.isConfigured
        case .jellyfin: return JellyfinService.isLoggedIn
        default: return PlatformAccount.isLoggedIn(kind)
        }
    }

    private func accountStatus(_ kind: PlatformKind) -> String {
        switch kind {
        case .spotify: return SpotifyService.isLoggedIn ? "已登录" : "未登录"
        case .navidrome, .jellyfin, .fnmusic: return isLoggedIn(kind) ? "已配置" : "未配置"
        default: return PlatformAccount.statusText(kind)
        }
    }

    private func logout(_ kind: PlatformKind) {
        switch kind {
        case .qq: QQMusicService.logout()
        case .netease:
            // 网易云退出时若 FM 进行中，先停 FM（清补歌来源）再退登录
            if player.isFMMode { player.stopFM() }
            NetEaseService.logout()
        case .kugou: KugouService.logout()
        case .bilibili: BilibiliService.logout()
        case .spotify:
            // 只删令牌，保留用户填的 Client ID
            SpotifyService.logout()
            KeychainStore.delete("qrlogin.spotify.loggedIn")
            KeychainStore.delete("qrlogin.spotify.cookies")
        case .youtubeMusic:
            // 只删登录态，保留高级设置里填的 API Key
            let savedKey = YouTubeService.apiKey
            YouTubeMusicService.logout()
            if let savedKey = savedKey {
                KeychainStore.save(savedKey, for: CredentialKeys.youtubeAPIKey)
            }
        case .appleMusic: AppleMusicWebService.logout()
        case .soundcloud: SoundCloudService.logout()
        case .migu: MiguService.logout()
        case .fivesing: FiveSingService.logout()
        case .tidal: TidalService.logout()
        case .fnmusic:
            Task {
                await FnMusicService.logout()
                await MainActor.run { refreshToken += 1 }
            }
        case .navidrome:
            KeychainStore.delete(CredentialKeys.subsonicPassword)
            PlatformAccount.logout(.navidrome)
        case .jellyfin:
            KeychainStore.delete(CredentialKeys.jellyfinPassword)
            KeychainStore.delete(CredentialKeys.jellyfinToken)
            PlatformAccount.logout(.jellyfin)
        default:
            PlatformAccount.logout(kind)
        }
        refreshToken += 1
    }

    // MARK: 音质

    private var qualitySection: some View {
        Section("播放音质") {
            Picker("Wi-Fi 时", selection: $settings.wifiQuality) {
                ForEach(AudioQuality.allCases) { quality in
                    Text(quality.rawValue).tag(quality)
                }
            }
            Picker("移动网络时", selection: $settings.cellularQuality) {
                ForEach(AudioQuality.allCases) { quality in
                    Text(quality.rawValue).tag(quality)
                }
            }
            HStack {
                Text("当前生效")
                Spacer()
                Text(settings.currentQualityDescription)
                    .foregroundColor(.secondary)
            }
            Text("音质越高越费流量。实际能播多高取决于你的平台账号权益（例如是否开通会员）；没有权益时会自动降到能播的档位并提示你。Deezer / Apple 试听固定为试听音质。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: 音质优化

    private var enhancementSection: some View {
        Section("音质优化") {
            Picker("均衡器", selection: $settings.eqPreset) {
                ForEach(EQPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            // 自定义 EQ：拖动任意滑杆即自动切到「自定义」，
            // 与预设互斥；选回预设即恢复预设增益，自定义值会保留。
            ForEach(Array(eqBandLabels.enumerated()), id: \.offset) { index, label in
                HStack(spacing: 10) {
                    Text(label)
                        .font(.caption)
                        .frame(width: 52, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(settings.effectiveEQGains[index]) },
                            set: { settings.setCustomEQGain(Float($0), at: index) }
                        ),
                        in: -12...12,
                        step: 1
                    )
                    Text(String(format: "%+.0f dB",
                                settings.effectiveEQGains[index]))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 52, alignment: .trailing)
                }
            }
            if settings.eqPreset == .custom {
                Button("重置自定义均衡器") {
                    settings.customEQGains = [0, 0, 0, 0, 0]
                }
                .font(.subheadline)
            }
            Toggle("响度均衡", isOn: $settings.loudnessNormalization)
            Text("均衡器在本机实时处理声音：选预设（流行/摇滚/人声等）用预设增益，拖动上方滑杆则自动切换为「自定义」，两者互斥。响度均衡让不同歌曲音量更接近。处理只在你的设备上进行。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var eqBandLabels: [String] {
        ["60Hz", "230Hz", "910Hz", "3.6kHz", "14kHz"]
    }

    // MARK: 播放

    private var playbackSection: some View {
        Section("播放") {
            HStack {
                Text("播放速度")
                Spacer()
                Text(String(format: "%.2gx", settings.playbackRate))
                    .foregroundColor(.secondary)
            }
            Slider(value: Binding(
                get: { Double(settings.playbackRate) },
                set: { newValue in
                    settings.playbackRate = Float(newValue)
                    player.setRate(Float(newValue))
                }
            ), in: 0.75...2.0, step: 0.05)

            HStack {
                Text("切歌淡入淡出")
                Spacer()
                Text(settings.crossfadeSeconds < 0.5 ? "关闭"
                     : String(format: "%.0f 秒", settings.crossfadeSeconds))
                    .foregroundColor(.secondary)
            }
            Slider(value: $settings.crossfadeSeconds, in: 0...8, step: 1)

            Picker("睡眠定时", selection: Binding(
                get: { player.sleepTimerMinutes },
                set: { value in
                    if value == -1 {
                        player.setSleepStopAfterCurrent()
                    } else {
                        player.setSleepTimer(minutes: value)
                    }
                }
            )) {
                Text("关闭").tag(0)
                Text("15 分钟").tag(15)
                Text("30 分钟").tag(30)
                Text("45 分钟").tag(45)
                Text("60 分钟").tag(60)
                Text("播完本曲停止").tag(-1)
            }
            if player.sleepStopAfterCurrent {
                Text("将在本曲播完后停止播放。播放页也有睡眠定时入口。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if player.sleepRemainingSeconds > 0 {
                Text("将在 \(formatTime(Double(player.sleepRemainingSeconds))) 后停止播放。播放页也有睡眠定时入口。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: 歌词

    private var lyricsSection: some View {
        Section("歌词") {
            Picker("歌词主题", selection: $settings.lyricsTheme) {
                ForEach(LyricsTheme.allCases, id: \.self) { theme in
                    Text(theme.rawValue).tag(theme)
                }
            }
            HStack {
                Text("歌词默认偏移")
                Spacer()
                Text(String(format: "%+.1f 秒", settings.defaultLyricOffset))
                    .foregroundColor(.secondary)
            }
            HStack {
                Button("提前 0.5 秒") { settings.defaultLyricOffset += 0.5 }
                Spacer()
                Button("重置") { settings.defaultLyricOffset = 0.1 }
                Spacer()
                Button("延后 0.5 秒") { settings.defaultLyricOffset -= 0.5 }
            }
            .font(.subheadline)
        }
    }

    // MARK: 外观

    private var appearanceSection: some View {
        Section("外观") {
            Picker("显示模式", selection: $settings.appearance) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
        }
    }

    // MARK: 存储

    private var storageSection: some View {
        Section("存储与数据") {
            HStack {
                Text("网络缓存")
                Spacer()
                Text(cacheText).foregroundColor(.secondary)
            }
            Button("清除网络缓存") {
                URLCache.shared.removeAllCachedResponses()
                updateCacheText()
            }
            Button("清除导入的歌单", role: .destructive) {
                confirmClearImported = true
            }
            Button("清除收藏与最近播放", role: .destructive) {
                confirmClearFavorites = true
            }
            Button("清除全部登录数据", role: .destructive) {
                confirmClearLogin = true
            }
            Text("本地导入的音乐文件不会被上面这些操作删除。清除全部登录数据后，各平台需要重新扫码登录。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .confirmationDialog("确定清除全部登录数据？各平台需要重新扫码登录。",
                            isPresented: $confirmClearLogin, titleVisibility: .visible) {
            Button("清除全部登录数据", role: .destructive) { clearAllLoginData() }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("确定清除全部导入的歌单？",
                            isPresented: $confirmClearImported, titleVisibility: .visible) {
            Button("清除", role: .destructive) { importedStore.clearAll() }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("确定清除收藏与最近播放？",
                            isPresented: $confirmClearFavorites, titleVisibility: .visible) {
            Button("清除", role: .destructive) { library.clearFavoritesAndRecent() }
            Button("取消", role: .cancel) {}
        }
    }

    private func clearAllLoginData() {
        for kind in PlatformKind.allCases {
            logout(kind)
        }
        for key in CredentialKeys.everyKey {
            KeychainStore.delete(key)
        }
        UserDefaults.standard.removeObject(forKey: "soundcloud.clientID.cache")
        UserDefaults.standard.removeObject(forKey: "soundcloud.clientID.cachedAt")
        refreshToken += 1
    }

    private func updateCacheText() {
        let bytes = URLCache.shared.currentDiskUsage
        cacheText = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    // MARK: 隐私

    private var privacySection: some View {
        Section("隐私") {
            NavigationLink(destination: PrivacyView()) {
                Label("隐私说明（不收集个人信息）", systemImage: "lock.shield")
            }
        }
    }

    // MARK: 关于

    private var aboutSection: some View {
        Section("关于") {
            HStack {
                Text("版本")
                Spacer()
                Text(appVersion).foregroundColor(.secondary)
            }
            NavigationLink(destination: ChangelogView()) {
                Label("版本更新说明", systemImage: "list.bullet.rectangle")
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("GitHub 仓库", systemImage: "chevron.left.forwardslash.chevron.right")
                Text("https://github.com/vipmystyle/FoliaPlayer")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
                HStack(spacing: 12) {
                    Button {
                        if let url = URL(string: "https://github.com/vipmystyle/FoliaPlayer") {
                            openURL(url)
                        }
                    } label: {
                        Label("打开仓库", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        UIPasteboard.general.string = "https://github.com/vipmystyle/FoliaPlayer"
                        copiedGitHub = true
                    } label: {
                        Label(copiedGitHub ? "已复制" : "复制链接",
                              systemImage: copiedGitHub ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                }
                .font(.caption)
            }
            .padding(.vertical, 2)
            Text("安装方式：未签名 IPA 可用 TrollStore 安装（永久签名、免 7 天刷新；TrollStore 仅支持部分 iOS 版本，如 15.0–16.6.1 及 17.0 等，以 TrollStore 官方说明为准），也可用 AltStore / Sideloadly 以免费 Apple ID 签名侧载（7 天需刷新）。")
                .font(.caption)
                .foregroundColor(.secondary)
            Text("沉浸式歌词音乐播放器。扫码登录网易云 / QQ / 酷狗 / Bilibili / TIDAL，一键授权 YouTube Music / Apple Music / SoundCloud / 咪咕等平台，获取你的个人歌单与收藏，按账号权益播放。QQ 音乐推荐微信扫码；QQ 账号扫码为实验性入口，最后一步协议未核实，可能无法完成登录。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - 隐私说明页

struct PrivacyView: View {
    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    AppIconView(size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("不收集你的任何个人信息").font(.headline)
                        Text("这是本 App 的硬性原则。").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("我们不做的事") {
                Label("不收集姓名、手机号、通讯录、照片、位置", systemImage: "person.crop.circle.badge.xmark")
                Label("不读取设备标识，不做广告与行为追踪", systemImage: "eye.slash")
                Label("不内置任何统计 / 广告 / 第三方 SDK", systemImage: "chart.bar.xaxis")
                Label("不申请相机、麦克风、通讯录、位置等权限", systemImage: "hand.raised")
                Label("没有我们的服务器，不经任何第三方中转", systemImage: "server.rack")
            }
            Section("登录信息怎么保存") {
                Text("扫码登录后，平台返回的登录信息（Cookie / 令牌）只保存在这台设备的钥匙串（Keychain）里，App 直接与各平台官方服务器通信。在「设置 → 清除全部登录数据」可一键全部删除。")
                    .font(.subheadline)
                Text("5sing 与酷狗音乐的登录信息相互独立保存：退出 5sing 只清除 5sing 的登录信息，不影响酷狗音乐的登录，反之亦然。带登录信息的 5sing 请求只走 https 加密连接。")
                    .font(.subheadline)
                Text("歌单、收藏、设置等数据只保存在本机。网络请求只发往你主动选择的平台，以及 Apple / Audius / LRCLIB（歌词）等播放所需服务。")
                    .font(.subheadline)
            }
            Section("聚合搜索会连哪些音源") {
                Text("「在线」页聚合搜索默认同时向这些音源发送你的搜索词：Openverse 免费音乐、Internet Archive 厂牌专辑、ccMixter 免费音乐、Wikimedia Commons 免费音乐、5sing 原创音乐、Apple 试听、Audius 全曲，以及你自己添加并开启的自定义音源。搜索词只发给已开启的音源，不经第三方中转。")
                    .font(.subheadline)
                Text("开关位置：「在线」页右上角「音源开关」可逐个关闭/开启每个音源并会记住设置；自定义音源在「平台 → 自定义音源」里管理，导入的配置默认关闭聚合搜索，确认域名后再手动开启。")
                    .font(.subheadline)
            }
            Section("说明") {
                Text("各平台账号权益（会员、音质、曲库）由平台决定，本 App 只播放平台按你的账号返回的地址，不绕过会员与版权限制。")
                    .font(.subheadline)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("隐私说明")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 版本更新说明页

struct ChangelogView: View {
    var body: some View {
        List {
            Section("v1.6.0 — 免费音源与聚合搜索版") {
                changelogRow("4 个内置免费音源", "平台页新增「内置免费音源」：Openverse（Jamendo CC 曲库）、Internet Archive 独立厂牌专辑、ccMixter、Wikimedia Commons，全部免登录免费全曲，逐曲标注署名与授权，长按可看详情并跳源站。")
                changelogRow("5sing 音源", "5sing 原创音乐做成音源：不登录也能看推荐、搜歌曲/歌单并免费播放；登录（官方页扫码/短信/账号密码/酷狗）后可看收藏歌单、关注与音乐盒。")
                changelogRow("聚合搜索", "「在线」页默认同时从全部已添加音源搜索（4 个内置免费音源 + 5sing + 自定义音源 + Apple/Audius），结果按音源分组；点「音源开关」可单独开关并记住。")
                changelogRow("自定义音源", "平台页可添加自己的搜索接口（声明式配置，不执行脚本）：填 URL 模板与字段映射即可搜索播放，支持导入/导出配置文本分享。")
                changelogRow("新图标与仓库链接", "App 图标已更换（桌面与 App 内同步）；设置页「关于」新增 GitHub 仓库链接，可打开可复制。")
            }
            Section("v1.5.1 — 播放页修复版") {
                changelogRow("播放页横竖屏修复", "修复播放页内容超出屏幕、返回按钮被挤出界面外的问题：竖屏单栏、横屏双栏自适应，封面与歌词按屏幕尺寸缩放；左上角常驻关闭按钮，也可下拉顶栏关闭。")
                changelogRow("TrollStore 安装", "未签名 IPA 可用 TrollStore 安装（永久签名、免 7 天刷新；仅支持部分 iOS 版本，以官方为准），AltStore / Sideloadly 方式不变。")
            }
            Section("v1.5.0 — 同步与逐字歌词版") {
                changelogRow("红心与歌单同步", "网易云 / QQ 音乐登录后，播放页与长按菜单可提交平台红心、添加到自建歌单；歌单页可新建歌单（网易云默认公开）、自建歌单可移除歌曲或删除歌单（删除前会二次确认）。结果未确认时会提示刷新确认，不要重复操作。本地收藏只存本机，与平台红心互不影响。")
                changelogRow("逐字歌词", "酷狗、网易云在平台下发逐字数据时支持逐字高亮歌词与译文，无逐字数据时自动回退整行；QQ 歌词暂为整行。")
                changelogRow("QQ 扫码", "QQ 平台页可选择微信扫码（推荐）或 QQ 账号扫码（实验性，未核实）；QQ 账号扫码最后一步协议尚未核实，可能无法完成，失败请改用微信扫码。")
            }
            Section("v1.4.0 — 发现与队列版") {
                changelogRow("每日推荐 / 私人 FM", "网易云平台页新增「发现」：每日推荐歌曲列表、私人 FM（队尾自动补歌，点下一首跳过）。需先扫码登录网易云；暂不支持「不喜欢」反馈，QQ / 酷狗推荐未核实暂不提供。")
                changelogRow("队列编辑", "播放队列可左滑删除、拖动排序、清空（保留当前）；在歌曲列表（在线搜索、本地、收藏、平台歌单等）长按歌曲可下一首播放、添加到队列、收藏或分享。")
                changelogRow("歌单页增强", "歌单头部可播放全部 / 随机播放；平台歌单页支持歌单内搜索过滤与下拉刷新（导入歌单详情暂不支持内搜索与下拉刷新）。")
                changelogRow("搜索历史", "在线与各平台搜索都会记在本机（最多 20 条），搜索页空态点选重搜，可单条删除或清空。")
                changelogRow("播放页补齐", "睡眠定时入口（15/30/45/60 分钟、播完本曲停止、剩余时间）、AirPlay 输出选择；设置里可拖动 5 段滑杆自定义均衡器。")
                changelogRow("最近播放修复", "自动切歌、队列点跳、锁屏切歌都会记录最近播放；收藏页左滑可删除单条记录。")
            }
            Section("v1.3.0 — 全平台歌单版") {
                changelogRow("更多平台", "新增 TIDAL 扫码登录；YouTube Music / Apple Music / SoundCloud / 咪咕一键官方网页登录（这些平台没有第三方扫码）；新增飞牛音乐 NAS 登录；汽水 / 波点协议受限，诚实标注并保留导入兜底。")
                changelogRow("全部歌单", "所有平台登录后分页拉全个人歌单与收藏 / 喜欢，不再只拉第一页或被数量上限截断。")
                changelogRow("歌词居中", "竖屏歌词当前行居中显示，打开播放页 / 切主题 / 旋转后自动重新居中，首尾行也能居中。")
                changelogRow("歌词同步", "进度高频采样、默认提前量、每首歌单独记住偏移；试听片段不再假装同步并给出提示；跨平台匹配优先全曲。")
            }
            Section("v1.2.0 — 扫码登录版") {
                changelogRow("扫码登录", "网易云 / QQ（微信扫码）/ 酷狗 / Bilibili 点开平台即可扫码登录，自动获取个人歌单与「我喜欢」收藏，点歌按账号权益播放。")
                changelogRow("更简单", "不再需要填 API 密钥等复杂配置；Spotify / YouTube 的开发者凭证收进高级设置。")
                changelogRow("音质选择", "Wi-Fi 与移动网络分别设置音质（自动 / 标准 / 高品质 / 无损），无权益时自动降档并提示。")
                changelogRow("音质优化", "均衡器预设（流行 / 摇滚 / 人声 / 低音增强等）+ 响度均衡，本机实时处理。")
                changelogRow("设置页", "账号管理、音质、均衡器、淡入淡出、睡眠定时、歌词、外观、存储清理一站搞定。")
                changelogRow("隐私", "不收集任何手机个人信息：无统计、无广告、无追踪，登录信息只存本机钥匙串，可一键清除。")
                changelogRow("图标", "新图标同时出现在桌面和 App 内（设置页 / 平台页）。")
            }
            Section("v1.1.0 — 多平台版") {
                changelogRow("平台页", "16 个平台一览，Navidrome / Jellyfin / Spotify / YouTube / Deezer 接入，公开歌单导入与跨平台匹配。")
                changelogRow("图标", "全新渐变声波图标。")
            }
            Section("v1.0.0 — 首版") {
                changelogRow("沉浸歌词", "全屏同步歌词三种主题，本地导入，Apple 试听与 Audius 全曲，后台播放与锁屏控制，iPhone / iPad 通用。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("版本更新说明")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func changelogRow(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline).bold()
            Text(detail).font(.caption).foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }
}
