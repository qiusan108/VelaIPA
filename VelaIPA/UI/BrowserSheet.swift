import SwiftUI
import WebKit

struct BrowserView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct BrowserSheet: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var model: AppModel
    @ObservedObject var root: AppModel
    @State private var showResults = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var confirmingRestart = false
    @State private var showDiagnostics = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if session.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }

                compactStatusBar
                if session.pendingCount > 0 || session.resolutionFailed {
                    HStack {
                        Label("清单 \(session.manifestCount)", systemImage: "doc.text")
                        Spacer()
                        Label("检查 \(session.probeCount)", systemImage: "shippingbox")
                        Spacer()
                        Text(session.pendingCount > 0 ? "处理中 \(session.pendingCount)" : "未通过验证")
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 8)
                    .background(Color(.secondarySystemBackground))
                }

                BrowserView(webView: session.webView)

                if session.profileURL != nil {
                    profilePanel
                }

                if !session.note.isEmpty && session.profileURL == nil {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(session.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemBackground))
                }

                bottomBar
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    session.continueAfterProfile()
                }
            }
            .confirmationDialog(
                "重新开始会清除当前描述文件 / MDM 调查状态，并重新请求最初的分发页。",
                isPresented: $confirmingRestart,
                titleVisibility: .visible
            ) {
                Button("确认重新开始", role: .destructive) {
                    session.reloadDistribution(fromEntry: true)
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showResults) {
                NavigationStack {
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            if root.browser.downloading { DownloadPanel(session: root.browser) }
                            if session.resultCount == 0 {
                                StatusBanner(text: session.pendingCount > 0 ? session.resolutionStage :
                                    (session.note.isEmpty ? "尚未发现安装入口，请返回网页点击下载按钮。" : session.note),
                                    busy: session.pendingCount > 0, found: false)
                            }
                            if let invite = model.testFlightInvite { TestFlightCard(invite: invite) }
                            ForEach(model.candidates) { candidate in
                                CandidateCard(candidate: candidate, session: root.browser, origin: session)
                            }
                            if session.resultCount > 0 || !root.browser.failures.isEmpty || root.browser.downloading {
                                Button("查看下载任务") {
                                    root.selectedTab = 2
                                    showResults = false
                                    dismiss()
                                }.buttonStyle(.bordered)
                            } else if !root.packages.isEmpty {
                                Button("查看安装包") {
                                    root.selectedTab = 1
                                    showResults = false
                                    dismiss()
                                }
                            }
                        }.padding()
                    }
                    .background(Color(.systemGroupedBackground))
                    .navigationTitle("识别结果")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("返回网页") { showResults = false } }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showDiagnostics) {
                DiagnosticsSheet(session: session)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .navigationTitle(session.pageURL?.host ?? "分发网页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        session.reloadCurrentPage()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新当前网页并保留会话")
                    .disabled(session.downloading)

                    Menu {
                        Toggle(
                            "Safari 兼容",
                            isOn: Binding(
                                get: { session.safariCompatibility },
                                set: { session.setSafariCompatibility($0) }
                            )
                        )
                        .disabled(session.downloading)

                        Button {
                            if let url = session.distributionURL {
                                openURL(url)
                            }
                        } label: {
                            Label("在 Safari 中打开", systemImage: "safari")
                        }

                        ShareLink(item: session.diagnosticExportURL) {
                            Label("导出诊断日志", systemImage: "doc.badge.arrow.up")
                        }

                        Button {
                            showDiagnostics = true
                        } label: {
                            Label("查看诊断信息", systemImage: "waveform.path.ecg")
                        }
                        .disabled(!hasDiagnostics)

                        Divider()

                        Button("放弃当前会话并重新开始", role: .destructive) {
                            confirmingRestart = true
                        }
                        .disabled(session.downloading)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
    }

    private var hasDiagnostics: Bool {
        !session.chainState.isEmpty || !session.webState.isEmpty || !session.routeDiagnosis.isEmpty
    }

    private var compactStatusBar: some View {
        HStack(spacing: 9) {
            Image(systemName: browserState.icon)
                .foregroundStyle(browserState.tint)

            Text(browserState.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)

            Spacer(minLength: 8)

            if session.pendingCount > 0 {
                ProgressView()
                    .controlSize(.mini)
            }

            if session.resultCount > 0 {
                Text("\(session.resultCount) 个结果")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.indigo)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.indigo.opacity(0.1), in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }

    private var browserState: (title: String, icon: String, tint: Color) {
        if session.downloading { return ("正在下载并检查安装包", "arrow.down.circle.fill", .blue) }
        if session.pendingCount > 0 { return (session.resolutionStage, "magnifyingglass", .indigo) }
        if session.resolutionFailed && session.resultCount == 0 && session.profileURL == nil {
            return ("未能验证安装包", "exclamationmark.circle.fill", .orange)
        }
        if session.profileURL != nil && session.awaitingProfileReturn {
            return ("需要在系统中确认描述文件", "gearshape.2.fill", .indigo)
        }
        if session.profileURL != nil { return ("已返回，正在等待网站更新", "clock.fill", .orange) }
        if session.resultCount > 0 { return ("已捕获安装入口", "checkmark.circle.fill", .green) }
        if session.isLoading { return ("正在载入分发页", "arrow.clockwise", .blue) }
        return ("正在监测网页中的安装入口", "viewfinder", .secondary)
    }

    private var profilePanel: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "gearshape.2.fill")
                    .foregroundStyle(.indigo)
                    .frame(width: 34, height: 34)
                    .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 3) {
                    Text("描述文件")
                        .font(.subheadline.weight(.semibold))
                    Text(session.inspectingProfile ? "正在检查…" : session.profileKind.rawValue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            Text(session.profileFlowHint)
                .font(.caption)
                .foregroundStyle(.secondary)

            profileProgress

            if session.profileEnrollmentChanged {
                Label(
                    "网站已经生成新的 MDM enrollment，请只使用当前这一份描述文件。",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            Button {
                if let url = session.prepareProfileHandoff() {
                    openURL(url)
                }
            } label: {
                Label(
                    session.awaitingProfileReturn ? "打开系统安装" : "重新打开描述文件",
                    systemImage: "arrow.down.doc"
                )
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(session.profileURL == nil || session.downloading)

            if session.awaitingProfileReturn {
                Button {
                    session.continueAfterProfile()
                } label: {
                    Text("已完成系统操作，继续当前会话")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(session.downloading || session.distributionURL == nil)
            } else {
                Label("已自动继续当前会话", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !session.profileEvidence.isEmpty || !session.profileRouteEvidence.isEmpty {
                DisclosureGroup("技术信息") {
                    VStack(alignment: .leading, spacing: 6) {
                        if !session.profileEvidence.isEmpty {
                            Text(session.profileEvidence)
                        }
                        if !session.profileRouteEvidence.isEmpty {
                            Text(session.profileRouteEvidence)
                        }
                        Text("VelaIPA 只把网站当前生成的原始描述文件交给 iOS；最终安装仍由系统设置确认。")
                    }
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 6)
                }
                .font(.caption)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
    }

    private var profileProgress: some View {
        HStack(spacing: 8) {
            ProfileStep(
                title: "安装",
                systemImage: "1.circle.fill",
                active: session.awaitingProfileReturn
            )
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            ProfileStep(
                title: "返回 App",
                systemImage: "2.circle.fill",
                active: !session.awaitingProfileReturn
            )
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            ProfileStep(
                title: "等待入口",
                systemImage: "3.circle.fill",
                active: !session.awaitingProfileReturn
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(session.awaitingProfileReturn ? "第 1 步，安装描述文件" : "已返回应用，正在等待安装入口")
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    session.webView.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 40, height: 32)
                }
                .disabled(!session.webView.canGoBack)
                .accessibilityLabel("后退")

                Spacer()

                Button {
                    session.onRescan?()
                } label: {
                    Label("重新识别", systemImage: "viewfinder")
                }
                .font(.subheadline.weight(.semibold))

                Spacer()

                Button {
                    showResults = true
                } label: {
                    Text("结果 · \(session.resultCount)")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)

            if session.pendingCount > 0 {
                Text("正在处理 \(session.pendingCount) 个入口…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
            }
        }
    }
}

private struct ProfileStep: View {
    let title: String
    let systemImage: String
    let active: Bool

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(active ? Color.indigo : Color.secondary)
            .lineLimit(1)
    }
}

private struct DiagnosticsSheet: View {
    @ObservedObject var session: BrowserSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !session.routeDiagnosis.isEmpty {
                    Section("判断") {
                        Text(session.routeDiagnosis)
                    }
                }

                if !session.chainState.isEmpty {
                    Section("链路") {
                        Text(session.chainState)
                    }
                }

                if !session.webState.isEmpty {
                    Section("网页状态") {
                        Text(session.webState)
                    }
                }

                Section {
                    Text("诊断信息只显示链路状态，不记录查询值、Cookie、请求正文或设备标识。")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.footnote.monospaced())
            .textSelection(.enabled)
            .navigationTitle("诊断信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: session.diagnosticExportURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}
