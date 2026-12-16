import SwiftUI

// MARK: - 自定义音源管理（增删改 / 导入导出 / 开关）

struct CustomSourceManageView: View {
    @ObservedObject private var store = CustomSourceStore.shared
    @State private var editingConfig: CustomSourceConfig?
    @State private var showImport = false
    @State private var showExport = false
    @State private var showExportConfirm = false
    @State private var noticeText: String?

    var body: some View {
        List {
            Section {
                Text("自定义音源是你自己填写的搜索接口说明（声明式配置，不执行任何脚本）。添加后会出现在平台页，并参与「在线」页的聚合搜索。配置只存本机。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Button {
                    editingConfig = CustomSourceConfig()
                } label: {
                    Label("添加音源", systemImage: "plus.circle")
                }
                Button {
                    showImport = true
                } label: {
                    Label("导入配置（粘贴 JSON）", systemImage: "square.and.arrow.down")
                }
                Button {
                    // 含请求头时先提醒：请求头可能带个人标识/令牌
                    if store.sources.contains(where: { $0.hasRequestHeaders }) {
                        showExportConfirm = true
                    } else {
                        showExport = true
                    }
                } label: {
                    Label("导出全部配置（分享文本）", systemImage: "square.and.arrow.up")
                }
                .disabled(store.sources.isEmpty)
                Text("导出文本包含全部配置（含 Referer / User-Agent 请求头），分享前请检查，不要把带令牌等敏感信息的配置发给别人。导入别人的配置会默认关闭聚合搜索，确认域名后再逐个开启。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let loadErrorText = store.loadErrorText {
                    Text(loadErrorText)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
                if let saveErrorText = store.saveErrorText {
                    Text(saveErrorText)
                        .font(.caption)
                        .foregroundColor(.red)
                }
                if let noticeText = noticeText {
                    Text(noticeText)
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }

            Section("我的音源（\(store.sources.count) 个）") {
                if store.sources.isEmpty {
                    Text("还没有自定义音源。点「添加音源」，按示例格式填你自己的接口；也可以导入别人分享的配置文本。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(store.sources) { config in
                        HStack(spacing: 12) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .foregroundColor(.pink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(config.name).lineLimit(1)
                                Text(config.searchURLTemplate)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { config.enabled },
                                set: { store.setEnabled($0, for: config) }
                            ))
                            .labelsHidden()
                            .accessibilityLabel("参与聚合搜索")
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            editingConfig = config
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets.sorted(by: >)
                        where store.sources.indices.contains(index) {
                            store.delete(store.sources[index])
                        }
                    }
                    Text("开关控制是否参与聚合搜索；点一行可编辑，左滑删除。删除音源不影响已收藏的歌曲（播放请求头会随配置一并移除）。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section("格式说明（小白版）") {
                Text("搜索 URL 模板：接口地址，{keyword} 是搜索词、{page} 是页码。例如 https://example.com/api/search?q={keyword}&page={page}")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("结果数组路径：返回 JSON 里歌曲列表的位置，如 data.list；如果返回本身就是数组，留空。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("字段映射：每首歌里标题/歌手/封面/时长/音频地址的字段名，嵌套用点号，如 song.name。时长填秒或毫秒都可以。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("示例配置（把 example.com 换成你的接口域名）：\n\(CustomSourceConfig.exampleJSON)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text("请只添加你有权使用的接口；App 不预置任何第三方接口，也不会执行配置里的任何代码。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("自定义音源")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingConfig) { config in
            CustomSourceEditorView(config: config) { saved in
                let ok = store.upsert(saved)
                if ok {
                    noticeText = "已保存音源「\(saved.name)」。"
                }
                return ok
            }
        }
        .sheet(isPresented: $showImport) {
            CustomSourceImportView { result in
                noticeText = "导入成功：新增 \(result.added) 个、更新 \(result.updated) 个。导入的音源已默认关闭聚合搜索，确认无误后在下方列表逐个开启。"
            }
        }
        .sheet(isPresented: $showExport) {
            ShareSheet(items: [store.exportJSON()])
        }
        .alert(isPresented: $showExportConfirm) {
            Alert(
                title: Text("导出包含请求头"),
                message: Text("有音源填了 Referer / User-Agent 请求头，导出文本会一并包含，可能带个人标识或令牌。确认要导出分享吗？"),
                primaryButton: .default(Text("仍要导出")) {
                    // 等 alert 收起后再弹分享页，避免 iOS 15 丢呈现
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showExport = true
                    }
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }
}

// MARK: - 编辑器

struct CustomSourceEditorView: View {
    @Environment(\.presentationMode) private var presentationMode
    @State private var config: CustomSourceConfig
    @State private var errorText: String?
    @State private var isTesting = false
    @State private var testResult: String?
    /// 返回是否保存成功；失败时编辑器不关闭并提示。
    var onSave: (CustomSourceConfig) -> Bool

    init(config: CustomSourceConfig, onSave: @escaping (CustomSourceConfig) -> Bool) {
        _config = State(initialValue: config)
        self.onSave = onSave
    }

    var body: some View {
        NavigationView {
            Form {
                Section("基本") {
                    TextField("音源名称（如：我的音乐站）", text: $config.name)
                    TextField("搜索 URL 模板（含 {keyword}）",
                              text: $config.searchURLTemplate)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    if config.usesInsecureHTTP {
                        Text("提醒：http 非加密地址可能被 iOS 拦截，建议用 https。")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                    TextField("结果数组路径（如 data.list，可留空）",
                              text: $config.resultPath)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                Section("字段映射") {
                    TextField("标题字段（如 title）", text: $config.titleField)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("歌手字段（如 artist）", text: $config.artistField)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("封面字段（可留空）", text: $config.artworkField)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("时长字段（可留空，秒或毫秒）",
                              text: $config.durationField)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("音频 URL 字段（如 url）", text: $config.audioURLField)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                Section(header: Text("请求头（可选）"),
                        footer: Text("请求头会随导出文本一起分享；如果里面填了令牌等敏感信息，导出分享前请先删除。")) {
                    TextField("Referer（可留空）", text: $config.referer)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    TextField("User-Agent（可留空）", text: $config.userAgent)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Toggle("参与聚合搜索", isOn: $config.enabled)
                }
                Section {
                    Button {
                        let example = CustomSourceConfig.example
                        config.name = example.name
                        config.searchURLTemplate = example.searchURLTemplate
                        config.resultPath = example.resultPath
                        config.titleField = example.titleField
                        config.artistField = example.artistField
                        config.artworkField = example.artworkField
                        config.durationField = example.durationField
                        config.audioURLField = example.audioURLField
                        errorText = nil
                        testResult = "已填入示例格式，请把 example.com 换成你的接口域名后再保存。"
                    } label: {
                        Label("填入示例格式", systemImage: "doc.text")
                    }
                    Button {
                        testSearch()
                    } label: {
                        if isTesting {
                            HStack {
                                ProgressView()
                                Text("测试中…")
                            }
                        } else {
                            Label("测试搜索（搜「test」）", systemImage: "magnifyingglass")
                        }
                    }
                    .disabled(isTesting)
                    if let testResult = testResult {
                        Text(testResult)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let errorText = errorText {
                        Text(errorText)
                            .font(.subheadline)
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle(config.name.isEmpty ? "添加音源" : "编辑音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func save() {
        config.name = config.name.trimmingCharacters(in: .whitespaces)
        if let error = config.validationError() {
            errorText = error
            return
        }
        // 重名校验：与另一个已有音源同名会让导入/开关互相覆盖
        let duplicate = CustomSourceStore.shared.sources.contains {
            $0.id != config.id
                && $0.name.lowercased() == config.name.lowercased()
        }
        if duplicate {
            errorText = "已有同名音源「\(config.name)」，请换个名字。"
            return
        }
        guard onSave(config) else {
            errorText = CustomSourceStore.shared.saveErrorText
                ?? "保存失败：无法写入本机存储，请检查设备空间后重试。"
            return
        }
        presentationMode.wrappedValue.dismiss()
    }

    private func testSearch() {
        if let error = config.validationError() {
            errorText = error
            return
        }
        errorText = nil
        isTesting = true
        testResult = nil
        let snapshot = config
        Task {
            do {
                let found = try await CustomSourceService.search(
                    config: snapshot, keyword: "test", page: 1)
                await MainActor.run {
                    isTesting = false
                    testResult = found.tracks.isEmpty
                        ? "接口有响应，但没解析到歌曲，请检查结果数组路径与字段映射。"
                        : "测试成功：解析到 \(found.tracks.count) 首，如「\(found.tracks[0].title) - \(found.tracks[0].artist)」。"
                }
            } catch {
                await MainActor.run {
                    isTesting = false
                    testResult = "测试失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - 导入

struct CustomSourceImportView: View {
    @Environment(\.presentationMode) private var presentationMode
    @State private var text = ""
    @State private var errorText: String?
    @State private var pendingConfigs: [CustomSourceConfig] = []
    @State private var showConfirm = false
    var onImported: (CustomSourceStore.ImportResult) -> Void

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 220)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Text("粘贴别人分享的音源配置 JSON（单个或数组）。点「预览」会先列出将要连接的域名让你确认；导入的音源默认关闭聚合搜索，确认无误后在列表里逐个开启。同名音源会被覆盖更新。导入前会逐条校验，不合法或重名会整批拒绝。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if let errorText = errorText {
                        Text(errorText)
                            .font(.subheadline)
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle("导入音源配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("预览") { previewImport() }
                        .disabled(text.trimmingCharacters(
                            in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert(isPresented: $showConfirm) {
                Alert(
                    title: Text("确认导入 \(pendingConfigs.count) 个音源？"),
                    message: Text(confirmMessage),
                    primaryButton: .default(Text("确认导入")) {
                        confirmImport()
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
        }
        .navigationViewStyle(.stack)
    }

    private var confirmMessage: String {
        var hosts: [String] = []
        for config in pendingConfigs where !hosts.contains(config.searchHost) {
            hosts.append(config.searchHost)
        }
        let existingNames = Set(CustomSourceStore.shared.sources
            .map { $0.name.lowercased() })
        let overwriteCount = pendingConfigs.filter {
            existingNames.contains($0.name.lowercased())
        }.count
        var lines = ["将连接的域名：\(hosts.joined(separator: "、"))"]
        if overwriteCount > 0 {
            lines.append("其中 \(overwriteCount) 个与现有音源同名，将覆盖更新。")
        }
        if pendingConfigs.contains(where: { $0.hasRequestHeaders }) {
            lines.append("配置包含请求头（Referer / User-Agent），搜索与播放时会带上。")
        }
        lines.append("导入后默认关闭聚合搜索，请确认域名可信后再逐个开启。")
        return lines.joined(separator: "\n")
    }

    private func previewImport() {
        do {
            pendingConfigs = try CustomSourceStore.shared.parseImport(text)
            errorText = nil
            showConfirm = true
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func confirmImport() {
        do {
            let result = try CustomSourceStore.shared
                .applyImport(pendingConfigs)
            onImported(result)
            presentationMode.wrappedValue.dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 单个自定义音源搜索页

struct CustomSourceSearchView: View {
    var config: CustomSourceConfig

    var body: some View {
        SourceSearchView(
            title: config.name,
            note: "自定义音源「\(config.name)」，按你的配置直连搜索播放。来源标注见每首歌下方。",
            searchPage: { keyword, page in
                try await CustomSourceService.search(
                    config: config, keyword: keyword, page: page)
            }
        )
    }
}
