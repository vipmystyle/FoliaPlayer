import SwiftUI

// MARK: - 平台写操作（红心同步 / 添加到歌单 / 歌单增删）
//
// 只支持网易云音乐与 QQ 音乐，且必须已扫码登录；其他平台不显示入口，
// 不做假操作。所有写操作都由用户明确点按触发，删除类操作在 UI 层
// 先二次确认。本地收藏（LibraryStore，只存本机）与平台红心（同步到
// 平台账号的「我喜欢」）是两回事，互不影响，文案上明确区分。
//
// 服务层契约（NetEaseService / QQMusicService 均为静态方法）：
// - NetEaseService.setLiked(trackID:liked:) / addToPlaylist(pid:trackID:) /
//   removeFromPlaylist(pid:trackID:) / createPlaylist(name:) /
//   deletePlaylist(pid:) / likedTrackIDs() -> Set<Int64>
// - QQMusicService.setLiked(songID:liked:) /
//   addToPlaylist(dirId:tid:songID:) / removeFromPlaylist(dirId:tid:songID:) /
//   createPlaylist(name:) / deletePlaylist(dirId:)
// - PlatformPlaylistSummary.isLikedPlaylist / .isSubscribed
// - 摘要 id：网易 netease-<pid>；QQ 自建 qq-<tid>-<dirid>、
//   收藏 qqfav-<tid>、我喜欢 qq-liked
// - Track.resolveKey：网易 netease:<id>；QQ qq:<mid>|<mediaMid>|<songId>
//   （旧格式无 songId，写操作时提示重新打开歌单刷新）

enum PlatformWriteActions {

    enum WritePlatform {
        case netease
        case qq

        var name: String {
            switch self {
            case .netease: return "网易云音乐"
            case .qq: return "QQ 音乐"
            }
        }

        var isLoggedIn: Bool {
            switch self {
            case .netease: return NetEaseService.isLoggedIn
            case .qq: return QQMusicService.isLoggedIn
            }
        }
    }

    // MARK: - 平台与 ID 解析

    /// 曲目所属的可写平台；优先看 resolveKey，旧数据退回 source。
    static func platform(for track: Track) -> WritePlatform? {
        if let key = track.resolveKey {
            if key.hasPrefix("netease:") { return .netease }
            if key.hasPrefix("qq:") { return .qq }
        }
        switch track.source {
        case "netease": return .netease
        case "qq": return .qq
        default: return nil
        }
    }

    /// 歌单摘要所属的可写平台（按摘要 id 前缀判断）。
    static func platform(for summary: PlatformPlaylistSummary) -> WritePlatform? {
        if summary.id.hasPrefix("netease-") { return .netease }
        if summary.id.hasPrefix("qq-") || summary.id.hasPrefix("qqfav-") { return .qq }
        return nil
    }

    /// 是否为用户自建歌单（可添加歌曲 / 移除歌曲 / 删除歌单）。
    /// 必须有服务层给出的正向证据（网易 creator id == 本人 uid /
    /// QQ 自建列表且 tid 有效）；收藏歌单、「我喜欢」、证据不足
    /// 的一律不算自建，不开放写入口。
    static func isOwnPlaylist(_ summary: PlatformPlaylistSummary) -> Bool {
        guard platform(for: summary) != nil else { return false }
        if summary.isSubscribed || summary.isLikedPlaylist { return false }
        if summary.id.hasPrefix("qqfav-") || summary.id == "qq-liked" { return false }
        return summary.isOwnPlaylist
    }

    /// 写操作失败文案：结果未确认时提示刷新确认、不要重复操作，
    /// 不断言状态没变；明确失败才用 definiteText 说明未生效。
    static func failureMessage(_ error: Error, definiteText: String) -> String {
        if let platformError = error as? PlatformError,
           platformError.isUnconfirmed {
            return "\(error.localizedDescription)\n请下拉刷新或到平台 App 里确认实际结果，确认前不要重复操作。"
        }
        return "\(error.localizedDescription)\n\(definiteText)"
    }

    private static func neteaseTrackID(_ track: Track) -> Int64? {
        if let key = track.resolveKey, key.hasPrefix("netease:") {
            return Int64(key.dropFirst("netease:".count))
        }
        if track.id.hasPrefix("netease-") {
            return Int64(track.id.dropFirst("netease-".count))
        }
        return nil
    }

    /// QQ 歌曲数字 id。旧格式 resolveKey（qq:<mid>|<mediaMid>）没有
    /// songId，返回 nil，调用方提示用户重新打开歌单刷新。
    private static func qqSongID(_ track: Track) -> Int64? {
        guard let key = track.resolveKey, key.hasPrefix("qq:") else { return nil }
        let parts = key.dropFirst("qq:".count).split(separator: "|").map(String.init)
        guard parts.count >= 3 else { return nil }
        return Int64(parts[2])
    }

    private static func qqMid(_ track: Track) -> String? {
        guard let key = track.resolveKey, key.hasPrefix("qq:") else { return nil }
        let parts = key.dropFirst("qq:".count).split(separator: "|").map(String.init)
        return parts.first
    }

    private static func neteasePlaylistID(_ summary: PlatformPlaylistSummary) -> Int64? {
        guard summary.id.hasPrefix("netease-") else { return nil }
        return Int64(summary.id.dropFirst("netease-".count))
    }

    /// QQ 自建歌单摘要 qq-<tid>-<dirid> 解析出 (tid, dirId)。
    private static func qqPlaylistIDs(_ summary: PlatformPlaylistSummary) -> (tid: Int64, dirId: Int64)? {
        let parts = summary.id.split(separator: "-").map(String.init)
        guard parts.count == 3, parts[0] == "qq",
              let tid = Int64(parts[1]), let dirId = Int64(parts[2]) else { return nil }
        return (tid, dirId)
    }

    // MARK: - 本地红心记录
    //
    // 只记录本 App 内确认过的平台红心状态（key -> 是否红心），
    // 用于菜单文案与 QQ 切换时判断当前状态，避免每次都拉「我喜欢」
    // 全量列表。用户在平台 App 里改过红心时记录可能过期，下一次
    // 切换后会以平台返回结果为准更新记录。

    private static let likedRecordKey = "platformWrite.likedRecord"
    private static let likedRecordOrderKey = "platformWrite.likedRecordOrder"
    /// 本地红心记录条数上限，超出按最旧先淘汰。
    private static let likedRecordLimit = 500

    private static func likedRecord() -> [String: Bool] {
        UserDefaults.standard.dictionary(forKey: likedRecordKey) as? [String: Bool] ?? [:]
    }

    private static func recordLiked(_ key: String, _ liked: Bool) {
        var record = likedRecord()
        var order = UserDefaults.standard.stringArray(
            forKey: likedRecordOrderKey) ?? []
        record[key] = liked
        order.removeAll { $0 == key }
        order.append(key)
        // 旧版本没有顺序表或记录已超限：先补齐顺序再淘汰最旧
        if order.count < record.count {
            order = record.keys.filter { !order.contains($0) } + order
        }
        while record.count > likedRecordLimit, let oldest = order.first {
            order.removeFirst()
            if oldest != key { record.removeValue(forKey: oldest) }
        }
        UserDefaults.standard.set(record, forKey: likedRecordKey)
        UserDefaults.standard.set(order, forKey: likedRecordOrderKey)
    }

    /// 清除某平台的红心本地记录（退出登录时调用；
    /// 清除全部登录数据逐个平台退出，一并覆盖）。
    static func clearLikedRecord(for platform: PlatformKind) {
        let prefixes: [String]
        switch platform {
        case .netease: prefixes = ["netease:"]
        case .qq: prefixes = ["qq:", "qqmid:"]
        default: return
        }
        var record = likedRecord()
        record = record.filter { entry in
            !prefixes.contains { entry.key.hasPrefix($0) }
        }
        let order = (UserDefaults.standard.stringArray(
            forKey: likedRecordOrderKey) ?? []).filter { key in
            !prefixes.contains { key.hasPrefix($0) }
        }
        UserDefaults.standard.set(record, forKey: likedRecordKey)
        UserDefaults.standard.set(order, forKey: likedRecordOrderKey)
    }

    private static func likedRecordKey(for track: Track) -> String? {
        switch platform(for: track) {
        case .netease:
            return neteaseTrackID(track).map { "netease:\($0)" }
        case .qq:
            if let songID = qqSongID(track) { return "qq:\(songID)" }
            return qqMid(track).map { "qqmid:\($0)" }
        case nil:
            return nil
        }
    }

    /// 本地已知的平台红心状态；nil 表示还不知道（菜单文案据此调整）。
    static func knownLikedState(_ track: Track) -> Bool? {
        guard let key = likedRecordKey(for: track) else { return nil }
        return likedRecord()[key]
    }

    // MARK: - 对外操作

    /// 这首歌能不能做平台写操作：网易 / QQ 曲目且对应平台已登录。
    /// 未登录或不支持的平台返回 false，UI 不显示写操作入口。
    static func canWrite(track: Track) -> Bool {
        guard let platform = platform(for: track) else { return false }
        return platform.isLoggedIn
    }

    /// 切换平台红心（同步到平台「我喜欢」），返回切换后的状态。
    /// 当前状态：网易查 likedTrackIDs 缓存；QQ 先查本地记录，
    /// 没有记录时拉一次「我喜欢」歌单确认。
    /// 正在进行中的红心切换（platform+trackID），防连点 /
    /// 多入口并发把状态切两次。
    private static var likeInFlight: Set<String> = []
    private static let likeInFlightLock = NSLock()

    static func toggleLike(track: Track) async throws -> Bool {
        guard let platform = platform(for: track) else {
            throw PlatformError.message("这首歌不是网易云或 QQ 音乐的歌曲，无法同步红心。可以先收藏到本地（只存这台设备）。")
        }
        guard platform.isLoggedIn else {
            throw PlatformError.message("请先在「平台」页扫码登录\(platform.name)，再同步红心。")
        }
        // 先解析歌曲编号并占位串行化，重复调用直接报错稍候
        let inFlightKey: String
        switch platform {
        case .netease:
            guard let trackID = neteaseTrackID(track) else {
                throw PlatformError.message("这首歌缺少网易云歌曲编号，请重新打开歌单刷新后再试。")
            }
            inFlightKey = "netease:\(trackID)"
        case .qq:
            guard let songID = qqSongID(track) else {
                throw PlatformError.message("这首歌是旧数据，缺少 QQ 音乐歌曲编号。请重新打开歌单刷新后再试。")
            }
            inFlightKey = "qq:\(songID)"
        }
        likeInFlightLock.lock()
        let alreadyRunning = likeInFlight.contains(inFlightKey)
        if !alreadyRunning { likeInFlight.insert(inFlightKey) }
        likeInFlightLock.unlock()
        guard !alreadyRunning else {
            throw PlatformError.message("这首歌的红心操作正在进行，请稍候再试。")
        }
        defer {
            likeInFlightLock.lock()
            likeInFlight.remove(inFlightKey)
            likeInFlightLock.unlock()
        }
        let newState: Bool
        switch platform {
        case .netease:
            guard let trackID = neteaseTrackID(track) else {
                throw PlatformError.message("这首歌缺少网易云歌曲编号，请重新打开歌单刷新后再试。")
            }
            let likedIDs = try await NetEaseService.likedTrackIDs()
            newState = !likedIDs.contains(trackID)
            try await NetEaseService.setLiked(trackID: trackID, liked: newState)
        case .qq:
            guard let songID = qqSongID(track) else {
                throw PlatformError.message("这首歌是旧数据，缺少 QQ 音乐歌曲编号。请重新打开歌单刷新后再试。")
            }
            let current: Bool
            if let known = knownLikedState(track) {
                current = known
            } else {
                let liked = try await QQMusicService.likedTracks()
                let mid = qqMid(track)
                current = liked.contains { item in
                    qqSongID(item) == songID || (mid != nil && qqMid(item) == mid)
                }
            }
            newState = !current
            try await QQMusicService.setLiked(songID: songID, liked: newState)
        }
        if let key = likedRecordKey(for: track) {
            recordLiked(key, newState)
        }
        return newState
    }

    /// 把歌曲添加到自己的平台歌单。
    static func addToPlaylist(track: Track, playlist: PlatformPlaylistSummary) async throws {
        guard let platform = platform(for: track),
              platform == self.platform(for: playlist) else {
            throw PlatformError.message("歌曲和歌单不在同一个平台，无法添加。")
        }
        guard platform.isLoggedIn else {
            throw PlatformError.message("请先在「平台」页扫码登录\(platform.name)，再添加歌曲。")
        }
        guard isOwnPlaylist(playlist) else {
            throw PlatformError.message("「\(playlist.title)」不是你自建的歌单，不能往里面加歌。")
        }
        switch platform {
        case .netease:
            guard let pid = neteasePlaylistID(playlist) else {
                throw PlatformError.message("歌单编号异常，请下拉刷新歌单列表后再试。")
            }
            guard let trackID = neteaseTrackID(track) else {
                throw PlatformError.message("这首歌缺少网易云歌曲编号，请重新打开歌单刷新后再试。")
            }
            try await NetEaseService.addToPlaylist(pid: pid, trackID: trackID)
        case .qq:
            guard let ids = qqPlaylistIDs(playlist) else {
                throw PlatformError.message("歌单编号异常，请下拉刷新歌单列表后再试。")
            }
            guard let songID = qqSongID(track) else {
                throw PlatformError.message("这首歌是旧数据，缺少 QQ 音乐歌曲编号。请重新打开歌单刷新后再试。")
            }
            try await QQMusicService.addToPlaylist(dirId: ids.dirId, tid: ids.tid, songID: songID)
        }
    }

    /// 从自己的平台歌单移除一首歌（只影响该歌单，不删歌曲本身，
    /// 也不影响本地收藏与平台红心）。UI 层须先二次确认。
    static func removeFromPlaylist(track: Track, playlist: PlatformPlaylistSummary) async throws {
        guard let platform = platform(for: playlist) else {
            throw PlatformError.message("这个歌单不支持移除歌曲。")
        }
        guard self.platform(for: track) == platform else {
            throw PlatformError.message("歌曲和歌单不在同一个平台，无法移除。")
        }
        guard platform.isLoggedIn else {
            throw PlatformError.message("请先在「平台」页扫码登录\(platform.name)，再移除歌曲。")
        }
        guard isOwnPlaylist(playlist) else {
            throw PlatformError.message("「\(playlist.title)」不是你自建的歌单，不能移除里面的歌曲。")
        }
        switch platform {
        case .netease:
            guard let pid = neteasePlaylistID(playlist) else {
                throw PlatformError.message("歌单编号异常，请下拉刷新歌单列表后再试。")
            }
            guard let trackID = neteaseTrackID(track) else {
                throw PlatformError.message("这首歌缺少网易云歌曲编号，请重新打开歌单刷新后再试。")
            }
            try await NetEaseService.removeFromPlaylist(pid: pid, trackID: trackID)
        case .qq:
            guard let ids = qqPlaylistIDs(playlist) else {
                throw PlatformError.message("歌单编号异常，请下拉刷新歌单列表后再试。")
            }
            guard let songID = qqSongID(track) else {
                throw PlatformError.message("这首歌是旧数据，缺少 QQ 音乐歌曲编号。请重新打开歌单刷新后再试。")
            }
            try await QQMusicService.removeFromPlaylist(dirId: ids.dirId, tid: ids.tid, songID: songID)
        }
    }

    /// 在平台账号里新建歌单，返回新歌单摘要。
    static func createPlaylist(platform: WritePlatform, name: String) async throws -> PlatformPlaylistSummary {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlatformError.message("请先给歌单起个名字。")
        }
        guard platform.isLoggedIn else {
            throw PlatformError.message("请先在「平台」页扫码登录\(platform.name)，再新建歌单。")
        }
        switch platform {
        case .netease:
            return try await NetEaseService.createPlaylist(name: trimmed)
        case .qq:
            return try await QQMusicService.createPlaylist(name: trimmed)
        }
    }

    /// 删除平台上的自建歌单（只删平台歌单，不影响本地收藏）。
    /// UI 层须先二次确认。
    static func deletePlaylist(_ playlist: PlatformPlaylistSummary) async throws {
        guard let platform = platform(for: playlist) else {
            throw PlatformError.message("这个歌单不支持在这里删除。")
        }
        guard platform.isLoggedIn else {
            throw PlatformError.message("请先在「平台」页扫码登录\(platform.name)，再删除歌单。")
        }
        guard isOwnPlaylist(playlist) else {
            throw PlatformError.message("「\(playlist.title)」不是你自建的歌单，不能在这里删除。")
        }
        switch platform {
        case .netease:
            guard let pid = neteasePlaylistID(playlist) else {
                throw PlatformError.message("歌单编号异常，请下拉刷新歌单列表后再试。")
            }
            try await NetEaseService.deletePlaylist(pid: pid)
        case .qq:
            guard let ids = qqPlaylistIDs(playlist) else {
                throw PlatformError.message("歌单编号异常，请下拉刷新歌单列表后再试。")
            }
            try await QQMusicService.deletePlaylist(dirId: ids.dirId)
        }
    }

    /// 当前平台可添加歌曲的自建歌单（排除收藏歌单与「我喜欢」）。
    static func ownPlaylists(platform: WritePlatform) async throws -> [PlatformPlaylistSummary] {
        let all: [PlatformPlaylistSummary]
        switch platform {
        case .netease:
            all = try await NetEaseService.myPlaylists()
        case .qq:
            all = try await QQMusicService.myPlaylists()
        }
        return all.filter { isOwnPlaylist($0) }
    }
}

// MARK: - 结果提示（无现成 toast 机制，统一用 alert）

struct WriteNotice: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

extension View {
    /// 写操作成功 / 失败提示。失败时如实显示平台返回的错误。
    func writeNoticeAlert(_ notice: Binding<WriteNotice?>) -> some View {
        alert(notice.wrappedValue?.title ?? "",
              isPresented: Binding(
                get: { notice.wrappedValue != nil },
                set: { if !$0 { notice.wrappedValue = nil } }
              )) {
            Button("知道了", role: .cancel) { notice.wrappedValue = nil }
        } message: {
            Text(notice.wrappedValue?.message ?? "")
        }
    }
}

// MARK: - 歌曲长按菜单（本地收藏与平台红心明确区分）

/// 歌曲行长按菜单：下一首 / 队列 / 收藏到本地 / 平台红心 / 添加到歌单 / 分享。
/// 「收藏到本地」只存这台设备；「红心同步到平台」同步到网易云 / QQ 音乐
/// 的「我喜欢」，两者互不影响。未登录或不支持的平台不显示写操作。
struct TrackContextMenuContent: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    var track: Track
    var onShare: () -> Void
    var onTogglePlatformLike: () -> Void
    var onAddToPlaylist: () -> Void

    var body: some View {
        Button {
            player.insertNext(track)
        } label: {
            Label("下一首播放", systemImage: "text.insert")
        }
        Button {
            player.appendToQueue(track)
        } label: {
            Label("添加到队列", systemImage: "text.append")
        }
        Button {
            library.toggleFavorite(track)
        } label: {
            Label(library.isFavorite(track) ? "取消本地收藏" : "收藏到本地（只存本机）",
                  systemImage: library.isFavorite(track) ? "heart.slash" : "heart")
        }
        if PlatformWriteActions.canWrite(track: track),
           let platform = PlatformWriteActions.platform(for: track) {
            Divider()
            Button {
                onTogglePlatformLike()
            } label: {
                Label(platformLikeTitle(platform), systemImage: "heart.circle")
            }
            Button {
                onAddToPlaylist()
            } label: {
                Label("添加到歌单（\(platform.name)）", systemImage: "text.badge.plus")
            }
        }
        Divider()
        Button {
            onShare()
        } label: {
            Label("分享", systemImage: "square.and.arrow.up")
        }
    }

    private func platformLikeTitle(_ platform: PlatformWriteActions.WritePlatform) -> String {
        switch PlatformWriteActions.knownLikedState(track) {
        case .some(true):
            return "取消平台红心（同步到\(platform.name)）"
        case .some(false):
            return "红心同步到\(platform.name)（我喜欢）"
        case .none:
            return "平台红心：点按切换（同步到\(platform.name)我喜欢）"
        }
    }
}

/// 歌曲行共用的写操作状态与动作（长按菜单触发，行视图持有）。
/// 用法：行视图声明 @State 并把 sheet / alert 挂到行上。
struct TrackWriteActionHandler {
    var track: Track
    var notice: Binding<WriteNotice?>

    func togglePlatformLike() {
        let track = self.track
        let notice = self.notice
        Task {
            do {
                let liked = try await PlatformWriteActions.toggleLike(track: track)
                let platformName = PlatformWriteActions.platform(for: track)?.name ?? "平台"
                await MainActor.run {
                    notice.wrappedValue = WriteNotice(
                        title: liked ? "已同步红心" : "已取消平台红心",
                        message: liked
                            ? "《\(track.title)》已加入\(platformName)的「我喜欢」。本地收藏不受影响。"
                            : "《\(track.title)》已从\(platformName)的「我喜欢」移除。本地收藏不受影响。"
                    )
                }
            } catch {
                await MainActor.run {
                    notice.wrappedValue = WriteNotice(
                        title: "红心同步失败",
                        message: PlatformWriteActions.failureMessage(
                            error,
                            definiteText: "平台上的红心没有改变，可以稍后再试。")
                    )
                }
            }
        }
    }
}

// MARK: - 添加到歌单（自建歌单列表）

struct AddToPlaylistSheet: View {
    var track: Track
    var onNotice: (WriteNotice) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [PlatformPlaylistSummary] = []
    @State private var isLoading = true
    @State private var errorText: String?
    @State private var busyPlaylistID: String?
    @State private var showCreate = false
    /// 本次刚新建的歌单 id：加歌失败时要明示「歌单已创建，
    /// 只是加歌失败」，避免用户以为没建好而重复新建。
    @State private var justCreatedPlaylistID: String?

    private var platform: PlatformWriteActions.WritePlatform? {
        PlatformWriteActions.platform(for: track)
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    Text("把《\(track.title)》添加到你在\(platform?.name ?? "平台")自建的歌单。收藏的歌单和「我喜欢」不在这里；本地收藏与平台歌单互不影响。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if isLoading {
                    Section {
                        HStack {
                            ProgressView()
                            Text("正在加载你的歌单…").foregroundColor(.secondary)
                        }
                    }
                } else if let errorText = errorText {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorText).foregroundColor(.orange).font(.subheadline)
                            Button("重试") { load() }
                                .buttonStyle(.bordered)
                        }
                    }
                } else if playlists.isEmpty {
                    Section {
                        Text("你还没有自建歌单。可以点下面「新建歌单」，建好后会自动把这首歌加进去。")
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                } else {
                    Section("我的自建歌单") {
                        ForEach(playlists) { playlist in
                            Button {
                                add(to: playlist)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "music.note.list")
                                        .foregroundColor(.pink)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.title)
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        if let count = playlist.trackCount {
                                            Text("\(count) 首")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if busyPlaylistID == playlist.id {
                                        ProgressView()
                                    }
                                }
                            }
                            .disabled(busyPlaylistID != nil)
                        }
                    }
                }
                Section {
                    Button {
                        showCreate = true
                    } label: {
                        Label("新建歌单并添加这首歌", systemImage: "plus.circle")
                    }
                    .disabled(platform == nil || busyPlaylistID != nil)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear { load() }
            .sheet(isPresented: $showCreate) {
                if let platform = platform {
                    CreatePlaylistSheet(platform: platform) { created in
                        justCreatedPlaylistID = created.id
                        playlists.insert(created, at: 0)
                        add(to: created)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func load() {
        guard let platform = platform else {
            isLoading = false
            errorText = "这首歌不支持添加到平台歌单。"
            return
        }
        isLoading = true
        errorText = nil
        Task {
            do {
                let loaded = try await PlatformWriteActions.ownPlaylists(platform: platform)
                await MainActor.run {
                    playlists = loaded
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = "歌单加载失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func add(to playlist: PlatformPlaylistSummary) {
        guard busyPlaylistID == nil else { return }
        busyPlaylistID = playlist.id
        Task {
            do {
                try await PlatformWriteActions.addToPlaylist(track: track, playlist: playlist)
                await MainActor.run {
                    busyPlaylistID = nil
                    dismiss()
                    onNotice(WriteNotice(
                        title: "已添加到歌单",
                        message: "《\(track.title)》已添加到\(platform?.name ?? "平台")歌单「\(playlist.title)」。"
                    ))
                }
            } catch {
                await MainActor.run {
                    busyPlaylistID = nil
                    if justCreatedPlaylistID == playlist.id {
                        errorText = "歌单「\(playlist.title)」已创建，只是加歌失败："
                            + PlatformWriteActions.failureMessage(
                                error,
                                definiteText: "歌单已经建好，不要重复新建；可以稍后长按歌曲再添加到这个歌单。")
                    } else {
                        errorText = "添加失败：" + PlatformWriteActions.failureMessage(
                            error,
                            definiteText: "歌曲没有加进去，可以换个歌单或稍后再试。")
                    }
                }
            }
        }
    }
}

// MARK: - 新建歌单

struct CreatePlaylistSheet: View {
    var platform: PlatformWriteActions.WritePlatform
    var onCreated: (PlatformPlaylistSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isCreating = false
    @State private var errorText: String?

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("歌单名称", text: $name)
                        .autocapitalization(.none)
                    Text(platform == .netease
                         ? "会在你的网易云账号里新建这个歌单，在网易云 App 里也能看到。注意：网易云新建歌单默认公开，其他人可能看到；如需私密，请创建后到网易云 App 里修改。本地收藏不受影响。"
                         : "会在你的\(platform.name)账号里新建这个歌单，在\(platform.name) App 里也能看到。本地收藏不受影响。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let errorText = errorText {
                    Section {
                        Text(errorText)
                            .font(.subheadline)
                            .foregroundColor(.orange)
                    }
                }
            }
            .navigationTitle("新建歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreating {
                        ProgressView()
                    } else {
                        Button("创建") { create() }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func create() {
        guard !isCreating else { return }
        isCreating = true
        errorText = nil
        Task {
            do {
                let created = try await PlatformWriteActions.createPlaylist(
                    platform: platform, name: name)
                await MainActor.run {
                    isCreating = false
                    dismiss()
                    onCreated(created)
                }
            } catch {
                await MainActor.run {
                    isCreating = false
                    errorText = "创建失败：" + PlatformWriteActions.failureMessage(
                        error,
                        definiteText: "歌单没有建好，可以改个名字或稍后再试。")
                }
            }
        }
    }
}
