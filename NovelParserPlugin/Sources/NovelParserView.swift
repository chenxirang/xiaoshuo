import SwiftUI
import UIKit

private struct ExportFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ReaderTarget: Identifiable {
    let id: Int
}

public struct NovelParserRootView: View {
    @StateObject private var vm = NovelParserViewModel()
    @State private var exportItem: ExportFileItem?
    @State private var readerTarget: ReaderTarget?

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            urlBar
            stepTabs
            if vm.step == .result {
                resultView
            } else {
                ZStack(alignment: .bottom) {
                    ParserWebView(viewModel: vm)
                    if vm.isLoading {
                        VStack {
                            ProgressView()
                                .padding(8)
                                .background(.ultraThinMaterial, in: Circle())
                                .padding(.top, 12)
                            Spacer()
                        }
                    }
                }
                controlPanel
            }
        }
        .sheet(item: $exportItem) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(item: $readerTarget) { target in
            readerSheet(chapterIndex: target.id)
        }
    }

    // MARK: - 章节阅读器（支持边读边预加载 + 上下章切换）
    private func readerSheet(chapterIndex: Int) -> some View {
        let safeIndex = max(0, min(max(0, vm.book.chapters.count - 1), chapterIndex))
        let hasChapter = vm.book.chapters.indices.contains(safeIndex)
        let chapter = hasChapter ? vm.book.chapters[safeIndex] : nil

        return NavigationStack {
            Group {
                if let chapter {
                    if vm.isFetchingSingleChapter && !chapter.isFetched {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("正在抓取「\(chapter.title)」…")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if chapter.isFetched {
                        ScrollView {
                            Text(chapter.content ?? "")
                                .font(.body)
                                .lineSpacing(7)
                                .padding()
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        VStack(spacing: 12) {
                            Text(chapter.error ?? "尚未抓取该章节正文")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Button("重试抓取本章") {
                                vm.openChapterForReading(at: safeIndex)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    Text("没有可阅读的章节")
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle(chapter?.title ?? "阅读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { readerTarget = nil }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        let prev = safeIndex - 1
                        if vm.book.chapters.indices.contains(prev) {
                            readerTarget = ReaderTarget(id: prev)
                            vm.openChapterForReading(at: prev)
                        }
                    } label: {
                        Label("上一章", systemImage: "chevron.left")
                    }
                    .disabled(safeIndex <= 0)

                    Spacer()

                    Text("第 \(safeIndex + 1)/\(vm.book.chapters.count) 章（预加载 \(vm.preloadAheadCount) 章）")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Spacer()

                    Button {
                        let next = safeIndex + 1
                        if vm.book.chapters.indices.contains(next) {
                            readerTarget = ReaderTarget(id: next)
                            vm.openChapterForReading(at: next)
                        }
                    } label: {
                        Label("下一章", systemImage: "chevron.right")
                    }
                    .disabled(safeIndex >= vm.book.chapters.count - 1)
                }
            }
        }
    }

    // MARK: - 顶部网址栏
    private var urlBar: some View {
        HStack(spacing: 8) {
            Button(action: vm.goBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
            }
            .disabled(!vm.canGoBack)

            TextField("输入小说网站网址", text: $vm.urlInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .onSubmit { vm.loadURL() }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

            Button("打开") { vm.loadURL() }
                .font(.subheadline.weight(.semibold))

            Button(action: vm.reload) {
                Image(systemName: "arrow.clockwise")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    // MARK: - 四步流程切换栏
    private var stepTabs: some View {
        HStack(spacing: 4) {
            ForEach(ParseStep.allCases) { s in
                Button {
                    vm.switchStep(s)
                } label: {
                    Text(s.title)
                        .font(.caption.weight(vm.step == s ? .bold : .regular))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(vm.step == s ? Color.accentColor : Color(.secondarySystemBackground))
                        .foregroundColor(vm.step == s ? .white : .primary)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .background(Color(.systemBackground))
    }

    // MARK: - 底部定位与抓取控制台
    private var controlPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(vm.statusMessage)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(2)

            // 字段选择按钮（详情页 / 目录页 / 正文页）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(PickField.fields(for: vm.step)) { field in
                        let hasSelector = !vm.rule.selector(for: field).isEmpty
                        Button {
                            vm.selectField(field)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: hasSelector ? "checkmark.circle.fill" : "circle")
                                    .font(.caption2)
                                Text(field.rawValue)
                                    .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(vm.activeField == field ? Color.blue.opacity(0.18) : Color(.tertiarySystemBackground))
                            .foregroundColor(vm.activeField == field ? .blue : .primary)
                            .clipShape(Capsule())
                        }
                    }
                }
            }

            // 当前字段选择器手动微调
            HStack(spacing: 6) {
                TextField(
                    "\(vm.activeField.rawValue) CSS 选择器（点击定位或手动填写）",
                    text: Binding(
                        get: { vm.rule.selector(for: vm.activeField) },
                        set: { newValue in
                            vm.rule.setSelector(newValue, for: vm.activeField)
                            if !vm.rule.domain.isEmpty { NovelStorage.shared.saveRule(vm.rule) }
                        }
                    )
                )
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))

                Button(vm.isPickMode ? "退出定位" : "点击定位") {
                    vm.setPickMode(!vm.isPickMode)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(vm.isPickMode ? Color.orange : Color.blue)
                .foregroundColor(.white)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            // 自定义抓取范围（仅正文页显示）
            if vm.step == .content && !vm.book.chapters.isEmpty {
                HStack(spacing: 6) {
                    Text("范围：第")
                        .font(.caption)
                    TextField("1", value: $vm.batchStartChapter, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 48)
                        .padding(.vertical, 4)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                    Text("～")
                        .font(.caption)
                    TextField("\(vm.book.chapters.count)", value: $vm.batchEndChapter, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 56)
                        .padding(.vertical, 4)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                    Text("章")
                        .font(.caption)
                    Spacer()
                    Stepper("预读 \(vm.preloadAheadCount) 章", value: $vm.preloadAheadCount, in: 1...30)
                        .font(.caption)
                        .fixedSize()
                }
            }

            // 步骤主操作按钮
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    switch vm.step {
                    case .detail:
                        Button("抓取简介") { vm.scrapeDetail() }
                            .buttonStyle(.borderedProminent)
                        Button("下一步：目录页") { vm.switchStep(.catalog) }
                            .buttonStyle(.bordered)
                    case .catalog:
                        Button("抓取全部标题") { vm.scrapeCatalog() }
                            .buttonStyle(.borderedProminent)
                        Button("下一步：正文页") { vm.switchStep(.content) }
                            .buttonStyle(.bordered)
                    case .content:
                        Button("预览当前页") { vm.scrapeCurrentContent() }
                            .buttonStyle(.bordered)
                        if vm.isBatchFetching {
                            Button("暂停抓取") { vm.stopBatchFetch() }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                        } else {
                            Button("抓取范围") {
                                vm.startBatchFetch(rangeOnly: true)
                            }
                            .buttonStyle(.borderedProminent)
                            Button("抓全部(\(vm.book.chapters.count))") {
                                vm.startBatchFetch(rangeOnly: false)
                            }
                            .buttonStyle(.bordered)
                        }
                        Button("边读边抓") { vm.switchStep(.result) }
                            .buttonStyle(.bordered)
                    case .result:
                        EmptyView()
                    }
                }
                .font(.caption.weight(.semibold))
            }

            if vm.isBatchFetching {
                ProgressView(value: vm.batchProgress)
            }

            if !vm.previewText.isEmpty {
                Text(vm.previewText)
                    .font(.caption2)
                    .foregroundColor(.primary)
                    .lineLimit(3)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
        .background(.ultraThinMaterial)
    }

    // MARK: - 第 4 步：结果预览与导出（支持点开即读 + 自动预加载后续章节）
    private var resultView: some View {
        List {
            Section("小说简介") {
                if vm.book.title.isEmpty && vm.book.intro.isEmpty {
                    Text("尚未抓取详情页简介").foregroundColor(.secondary)
                } else {
                    Text(vm.book.title.isEmpty ? "（未命名）" : vm.book.title).font(.headline)
                    if !vm.book.author.isEmpty {
                        Text("作者：\(vm.book.author)").font(.subheadline).foregroundColor(.secondary)
                    }
                    if !vm.book.intro.isEmpty {
                        Text(vm.book.intro).font(.subheadline)
                    }
                }
            }

            Section("预加载与导出") {
                Stepper("阅读时自动预加载后续 \(vm.preloadAheadCount) 章", value: $vm.preloadAheadCount, in: 1...30)
                    .font(.subheadline)

                HStack(spacing: 12) {
                    Button("导出 TXT") {
                        if let url = vm.exportTXTURL() {
                            exportItem = ExportFileItem(url: url)
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Button("导出 JSON") {
                        if let url = vm.exportJSONURL() {
                            exportItem = ExportFileItem(url: url)
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }

            Section("章节列表（已缓存 \(vm.book.fetchedCount)/\(vm.book.chapters.count)，点开即边读边预加载）") {
                ForEach(Array(vm.book.chapters.enumerated()), id: \.element.id) { idx, chapter in
                    Button {
                        readerTarget = ReaderTarget(id: idx)
                        vm.openChapterForReading(at: idx)
                    } label: {
                        HStack {
                            Text("\(chapter.index). \(chapter.title)")
                                .font(.subheadline)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Spacer()
                            if chapter.isFetched {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                            } else if chapter.error != nil {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                            } else {
                                Image(systemName: "arrow.down.circle").foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // iPad 兼容：防止 popover 位置异常或空白弹窗
        if let pop = vc.popoverPresentationController {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let rootView = scene?.windows.first(where: \.isKeyWindow)?.rootViewController?.view
            pop.sourceView = rootView
            if let rootView {
                pop.sourceRect = CGRect(x: rootView.bounds.midX, y: rootView.bounds.midY, width: 1, height: 1)
            }
            pop.permittedArrowDirections = []
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
