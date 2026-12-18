import SwiftUI

struct MainView: View {
    @ObservedObject var model: AppModel

    @ObservedObject private var session: BrowserSession
    init(model: AppModel) {
        self.model = model
        self.session = model.browser
    }
    var body: some View {
        TabView(selection: $model.selectedTab) {
            NavigationStack { DiscoverView(model: model) }
                .tabItem { Label("识别", systemImage: "link") }
                .tag(0)

            NavigationStack { TransferView(session: session, model: model) }
                .tabItem { Label("下载", systemImage: "arrow.down.circle") }
                .badge(session.waiting.count + session.failures.count + (session.downloading ? 1 : 0))
                .tag(2)
            NavigationStack { FilesView(model: model) }
                .tabItem { Label("安装包", systemImage: "shippingbox") }
                .tag(1)
        }
        .sheet(isPresented: $model.showBrowser) {
            BrowserSheet(session: model.browser, model: model)
        }
    }
}

struct DiscoverView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var session: BrowserSession
    init(model: AppModel) {
        self.model = model
        self.session = model.browser
    }
    @FocusState private var focused: Bool

    private var resultCount: Int {
        model.candidates.count + (model.testFlightInvite == nil ? 0 : 1)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                inputCard

                if model.busy || model.status != "粘贴分发页或安装链接，开始识别" {
                    StatusBanner(text: model.busy && !session.resolutionStage.isEmpty ? session.resolutionStage : model.status, busy: model.busy, found: resultCount > 0)
                }

                TransferShortcut(session: model.browser, model: model)

                if resultCount > 0 {
                    HStack {
                        Text("识别结果")
                            .font(.headline)
                        Spacer()
                        Text("\(resultCount)")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    if let invite = model.testFlightInvite {
                        TestFlightCard(invite: invite)
                    }

                    ForEach(model.candidates) { candidate in
                        CandidateCard(candidate: candidate, session: model.browser)
                    }
                } else if !model.busy {
                    EmptyDiscoveryCard()
                }
            }
            .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("VelaIPA")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focused = false }
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("安装页或链接", systemImage: "link")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !model.input.isEmpty {
                    Button {
                        model.input = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空链接")
                }
            }

            TextField("https://…", text: $model.input, axis: .vertical)
                .lineLimit(2...3)
                .font(.body.monospaced())
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .padding(14)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

            HStack(spacing: 12) {
                PasteButton(payloadType: String.self) { values in
                    if let value = values.first { model.input = value }
                }
                .buttonBorderShape(.roundedRectangle)
                .labelStyle(.titleOnly)
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    focused = false
                    model.analyze()
                } label: {
                    HStack(spacing: 7) {
                        if model.busy { ProgressView().tint(.white) }
                        Text(model.busy ? "识别中" : "开始识别")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .disabled(model.busy || model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Button {
                focused = false
                model.openBrowser()
            } label: {
                Label("在浏览器中识别", systemImage: "safari")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if model.busy {
                Button("取消识别", role: .cancel) {
                    model.cancelAnalysis()
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(17)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }
}

struct StatusBanner: View {
    let text: String
    let busy: Bool
    let found: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .padding(.top, 1)
            } else {
                Image(systemName: icon)
                    .foregroundStyle(tint)
            }

            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private var tint: Color {
        if busy { return .blue }
        if found { return .green }
        if text.contains("失败") || text.contains("未") || text.contains("请") { return .orange }
        return .secondary
    }

    private var icon: String {
        if found {
            return "checkmark.circle.fill"
        }
        if text.contains("失败") || text.contains("未") || text.contains("请") {
            return "exclamationmark.circle.fill"
        }
        return "info.circle.fill"
    }
}

struct EmptyDiscoveryCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("遇到动态安装页？")
                .font(.headline)

            DiscoveryStep(number: 1, text: "打开内置浏览器")
            DiscoveryStep(number: 2, text: "点击网页上的下载按钮，无需信任证书")
            DiscoveryStep(number: 3, text: "点「结果」查看可下载的安装包")
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct DiscoveryStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(spacing: 11) {
            Text("\(number)")
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(.indigo)
                .frame(width: 24, height: 24)
                .background(.indigo.opacity(0.1), in: Circle())
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

struct TestFlightCard: View {
    let invite: TestFlightInvite
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "airplane.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                    .frame(width: 46, height: 46)
                    .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 5) {
                    Text(invite.displayName)
                        .font(.headline)
                    HStack(spacing: 7) {
                        Badge(text: "TestFlight", systemImage: "airplane")
                        Badge(text: invite.state.label, systemImage: "circle.fill")
                    }
                    Text("join code · \(invite.code)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            if let description = invite.description {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }

            Text("公开邀请页没有暴露 plist / IPA。兼容构建由 Apple TestFlight 负责接受与下载。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button(copied ? "已复制" : "复制链接") {
                    UIPasteboard.general.url = invite.url
                    copied = true
                }
                .buttonStyle(.bordered)

                Spacer()

                Link(destination: invite.url) {
                    Label("打开 TestFlight", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
            }
            .font(.subheadline)
            .controlSize(.large)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct CandidateCard: View {
    let candidate: Candidate
    @ObservedObject var session: BrowserSession
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .font(.title2)
                    .foregroundStyle(.indigo)
                    .frame(width: 46, height: 46)
                    .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 5) {
                    Text(candidate.name)
                        .font(.headline)
                        .lineLimit(2)
                    Text(candidate.url.host ?? "未知来源")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 7) {
                        Badge(text: "IPA", systemImage: "shippingbox")
                        Badge(text: "文件头已验证", systemImage: "checkmark.seal")
                    }

                    if let version = candidate.version {
                        Text("版本 \(version)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let bytes = candidate.verifiedBytes, bytes > 0 {
                Text("\(candidate.source) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(candidate.source)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button(copied ? "已复制" : "复制地址") {
                    UIPasteboard.general.url = candidate.url
                    copied = true
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    if session.canResume(candidate) { session.resume(candidate) } else { session.start(candidate) }
                } label: {
                    Label(session.containsTask(candidate) ? "已在队列" : (session.canResume(candidate) ? "尝试续传" : (session.downloading ? "加入队列" : "下载 IPA")), systemImage: "arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.containsTask(candidate))
            }
            .font(.subheadline)
            .controlSize(.large)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct Badge: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
    }
}

struct DownloadPanel: View {
    @ObservedObject var session: BrowserSession

    var body: some View {
        if session.downloading {
            VStack(alignment: .leading, spacing: 10) {
                if let name = session.downloadName {
                    HStack {
                        Label(session.checking ? "检查安装包" : "正在下载",
                              systemImage: session.checking ? "checkmark.shield" : "arrow.down.circle")
                            .font(.headline)

                        Spacer()

                        if !session.checking {
                            Button(session.pausing ? "暂停中" : "暂停") { session.pauseDownload() }
                                .disabled(!session.canPause)
                                .font(.subheadline)
                            Button("取消", role: .destructive) {
                                session.cancelDownload()
                            }.disabled(session.pausing)
                            .font(.subheadline)
                        }
                    }
                    .buttonStyle(.borderless)
                    Text(name)
                        .font(.subheadline)
                        .lineLimit(2)

                    if session.expected > 0 && !session.checking {
                        ProgressView(
                            value: Double(min(session.received, session.expected)),
                            total: Double(session.expected)
                        )
                        Text("\(ByteCountFormatter.string(fromByteCount: session.received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: session.expected, countStyle: .file))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                        Text(ByteCountFormatter.string(fromByteCount: session.received, countStyle: .file)).font(.caption)
                    }
                }

                if session.checking {
                    Text("正在核对安装包结构和 SHA-256")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))
        }
    }
}

struct FilesView: View {
    @ObservedObject var model: AppModel
    @State private var toDelete: SavedPackage?
    @State private var query = ""
    @State private var order = "最新"
    private var visible: [SavedPackage] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.packages.filter { item in
            key.isEmpty || [item.name, item.version, item.bundleID, item.sha256].contains { $0.localizedCaseInsensitiveContains(key) }
        }.sorted { left, right in
            switch order {
            case "最大": return left.bytes > right.bytes
            case "名称": return left.name.localizedStandardCompare(right.name) == .orderedAscending
            default: return left.date > right.date
            }
        }
    }

    var body: some View {
        List {
            if model.packages.isEmpty {
                ContentUnavailableView(
                    "还没有安装包",
                    systemImage: "shippingbox",
                    description: Text("完成下载并通过文件检查后，安装包会显示在这里。")
                )
            } else {
                Section {
                    if visible.isEmpty { ContentUnavailableView.search(text: query) }
                    ForEach(visible) { package in
                        packageRow(package)
                            .swipeActions {
                                Button("删除", role: .destructive) {
                                    toDelete = package
                                }
                            }
                    }
                } header: {
                    Text("\(visible.count) 个安装包 · \(ByteCountFormatter.string(fromByteCount: visible.reduce(Int64(0)) { $0 + $1.bytes }, countStyle: .file))")
                } footer: {
                    Text("结构检查不代表签名有效、来源可信或一定能在当前设备运行。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("安装包")
        .searchable(text: $query, prompt: "名称、版本、Bundle ID 或 SHA-256")
        .toolbar {
            Menu {
                Picker("排序", selection: $order) {
                    Text("最近保存").tag("最新")
                    Text("文件最大").tag("最大")
                    Text("名称").tag("名称")
                }
            } label: { Label("排序", systemImage: "arrow.up.arrow.down") }
        }
        .confirmationDialog(
            "删除「\(toDelete?.name ?? "安装包")」？",
            isPresented: Binding(
                get: { toDelete != nil },
                set: { if !$0 { toDelete = nil } }
            ), titleVisibility: .visible
        ) {
            if let package = toDelete {
                Button("删除文件", role: .destructive) {
                    model.delete(package)
                    toDelete = nil
                }
            }
        }
    }

    private func packageRow(_ package: SavedPackage) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .foregroundStyle(.indigo)
                    .frame(width: 38, height: 38)
                    .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    Text(package.name)
                        .font(.headline)
                        .lineLimit(2)
                    Text("\(package.version) · \(ByteCountFormatter.string(fromByteCount: package.bytes, countStyle: .file))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(package.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Spacer()

                ShareLink(item: package.url) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
            }

            HStack {
                Label("结构已验证", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                Spacer()
                Text(package.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            DisclosureGroup("文件详情") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("SHA-256")
                        .font(.caption.bold())
                    Text(package.sha256)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Text("已检查 IPA 结构、主应用信息和主可执行文件条目。未验证签名有效性或运行兼容性。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
            .font(.subheadline)
        }
        .padding(.vertical, 8)
    }
}

private struct TransferShortcut: View {
    @ObservedObject var session: BrowserSession
    let model: AppModel
    var body: some View {
        if session.downloading || !session.failures.isEmpty {
            Button {
                model.selectedTab = 2
            } label: {
                HStack {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.indigo)
                    VStack(alignment: .leading) {
                        Text(session.downloadName ?? "有下载未完成").lineLimit(1)
                        Text("排队 \(session.waiting.count) · 暂停 \(session.paused.count) · 失败 \(session.failures.count - session.paused.count)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .padding().background(.background, in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.plain)
        }
    }
}

private struct TransferView: View {
    @ObservedObject var session: BrowserSession
    let model: AppModel
    var body: some View {
        List {
            if session.downloading {
                Section("当前任务") { DownloadPanel(session: session).listRowInsets(EdgeInsets()) }
            } else if session.failures.isEmpty {
                ContentUnavailableView("暂无下载任务", systemImage: "arrow.down.circle",
                    description: Text("在识别结果中选择安装包，下载完成后会自动归档。"))
            }
            if !session.waiting.isEmpty {
                Section("排队中 · \(session.waiting.count)") {
                    ForEach(session.waiting) { item in
                        HStack {
                            Text(item.name).lineLimit(2)
                            Spacer()
                            Button("移除") { session.discard(item) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            if !session.failures.isEmpty {
                Section("未完成") {
                    ForEach(session.failures) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.name).font(.headline)
                            Text(session.failureReasons[item.id] ?? "下载失败").font(.subheadline).foregroundStyle(.secondary)
                            HStack {
                                if session.canResume(item) {
                                    Button("尝试续传") { session.resume(item) }
                                }
                                Button("从头下载") { session.start(item) }
                                Spacer()
                                Button("移除", role: .destructive) { session.discard(item) }
                            }.buttonStyle(.borderless)
                        }.padding(.vertical, 5)
                    }
                }
            }
            Section {
                Button { model.selectedTab = 1 } label: {
                    HStack {
                        Label("已保存的安装包", systemImage: "shippingbox")
                        Spacer()
                        Text("\(model.packages.count)").monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }
            } footer: { Text("下载按加入顺序进行。暂停后会处理下一项。断点仅在本次运行内有效，无法续传时可从头下载。") }
        }
        .navigationTitle("下载")
    }
}
