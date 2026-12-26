import SwiftUI
import UIKit

private struct ExportFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

public struct NovelParserRootView: View {
    @StateObject private var vm = NovelParserViewModel()
    @State private var exportItem: ExportFileItem?
    @State private var showReaderModeConfig = false
    @State private var showFullReader = false
    @State private var markerActionField: PickField?
    @State private var showParserWorkspace = false

    public init() {}

    public var body: some View {
        Group {
            if showParserWorkspace {
                parserWorkspaceView
            } else {
                bookshelfHomeView
            }
        }
        .sheet(item: $exportItem) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showReaderModeConfig) {
            readerModeConfigSheet
        }
        .fullScreenCover(isPresented: $showFullReader) {
            CleanReaderView(vm: vm) {
                showFullReader = false
            }
        }
    }

    // MARK: - 网页解析工作台（四步流程）
    private var parserWorkspaceView: some View {
        VStack(spacing: 0) {
            urlBar
            stepTabs
            if vm.step == .result {
                resultListView
            } else if vm.step == .about {
                aboutView
            } else {
                ZStack {
                    ParserWebView(viewModel: vm)

                    // 顶部黑色标记提示胶囊（对标参考图 3/4）
                    if vm.isPickMode {
                        VStack {
                            HStack(spacing: 8) {
                                Text(vm.activeField.markerBanner)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                                Button("打开") {
                                    showReaderModeConfig = true
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Color.blue, in: Capsule())
                                .foregroundColor(.white)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.88), in: Capsule())
                            .padding(.top, 10)
                            Spacer()
                        }
                    } else if vm.isLoading {
                        VStack {
                            ProgressView()
                                .padding(8)
                                .background(.ultraThinMaterial, in: Circle())
                                .padding(.top, 12)
                            Spacer()
                        }
                    }

                    // 底部悬浮 扩大 / 缩小 / 确定 / 取消 工具条（对标参考图 3/4）
                    if vm.isPickMode {
                        VStack(spacing: 10) {
                            Spacer()
                            if let info = vm.pendingPickInfo, !info.text.isEmpty {
                                Text(info.text)
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(Color.black.opacity(0.85), in: Capsule())
                                    .padding(.horizontal, 16)
                            }
                            HStack(spacing: 10) {
                                floatingPickButton("扩大") { vm.expandSelection() }
                                floatingPickButton("缩小") { vm.shrinkSelection() }
                                floatingPickButton("确定", accent: true) { vm.confirmSelection() }
                                floatingPickButton("取消") { vm.cancelSelection() }
                            }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                        }
                    }
                }
                if !vm.isPickMode {
                    controlPanel
                }
            }
        }
    }

    private func floatingPickButton(_ title: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(accent ? Color.blue : Color.black.opacity(0.75), in: Capsule())
        }
    }

    // MARK: - 顶部网址栏
    private var urlBar: some View {
        HStack(spacing: 8) {
            Button {
                showParserWorkspace = false
            } label: {
                Image(systemName: "books.vertical")
                    .font(.system(size: 16, weight: .semibold))
            }
            .accessibilityLabel("返回书架")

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

            Button {
                showReaderModeConfig = true
            } label: {
                Image(systemName: "book.pages")
                    .font(.system(size: 16, weight: .semibold))
            }
            .accessibilityLabel("阅读模式")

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
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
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

    // MARK: - 底部紧凑控制台
    private var controlPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(vm.statusMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("阅读模式") {
                    showReaderModeConfig = true
                }
                .font(.caption.weight(.semibold))
            }

            // 字段选择
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(PickField.fields(for: vm.step)) { field in
                        let marked = !vm.rule.selector(for: field).isEmpty
                        Button {
                            vm.selectField(field)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: marked ? "checkmark.circle.fill" : "circle")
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

            // 定位与操作
            HStack(spacing: 6) {
                TextField(
                    "\(vm.activeField.rawValue) 选择器",
                    text: Binding(
                        get: { vm.rule.selector(for: vm.activeField) },
                        set: { val in
                            vm.rule.setSelector(val, for: vm.activeField)
                            NovelStorage.shared.saveRule(vm.rule)
                        }
                    )
                )
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))

                Button("点击标记") {
                    vm.startMarking(field: vm.activeField)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.blue, in: RoundedRectangle(cornerRadius: 6))
                .foregroundColor(.white)
            }

            if vm.step == .content && !vm.book.chapters.isEmpty {
                HStack(spacing: 6) {
                    Text("范围：第").font(.caption)
                    TextField("1", value: $vm.batchStartChapter, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 44)
                        .padding(.vertical, 4)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                    Text("～").font(.caption)
                    TextField("\(vm.book.chapters.count)", value: $vm.batchEndChapter, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 52)
                        .padding(.vertical, 4)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                    Text("章").font(.caption)
                    Spacer()
                    Text("预读").font(.caption)
                    TextField("5", value: $vm.preloadAheadCount, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 44)
                        .padding(.vertical, 4)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                    Text("章 延迟").font(.caption)
                    TextField("1.0", value: $vm.preloadDelaySeconds, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 44)
                        .padding(.vertical, 4)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                    Text("秒").font(.caption)
                }
            }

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
                            Button("抓取范围") { vm.startBatchFetch(rangeOnly: true) }
                                .buttonStyle(.borderedProminent)
                        }
                        Button("进入阅读模式") {
                            vm.switchStep(.result)
                        }
                        .buttonStyle(.bordered)
                    case .result, .about:
                        EmptyView()
                    }
                }
                .font(.caption.weight(.semibold))
            }

            if vm.isBatchFetching {
                ProgressView(value: vm.batchProgress)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial)
    }

    // MARK: - 阅读模式规则配置 Sheet（对标参考图 2 / 5 / 6）
    private var readerModeConfigSheet: some View {
        NavigationStack {
            Form {
                Section("标题（必填）") {
                    TextField("请输入标题", text: $vm.book.title)
                }

                Section("请标记目录（必填）") {
                    markerRow(field: .chapterList, hint: "未标记（必填）")
                    markerRow(field: .catalogNextPage, hint: "自动识别，必要时点选")
                }

                Section("请标记章节正文（必填）") {
                    markerRow(field: .contentBody, hint: "未标记（必填）")
                }

                Section("请标记章节（选填）") {
                    markerRow(field: .prevPage, hint: "自动识别，必要时点选")
                    markerRow(field: .nextPage, hint: "自动识别，必要时点选")
                }

                Section {
                    Button(role: .destructive) {
                        vm.clearCurrentRule()
                    } label: {
                        Text("删除")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .navigationTitle("阅读模式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        showReaderModeConfig = false
                    } label: {
                        Image(systemName: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        showReaderModeConfig = false
                        if !vm.rule.chapterLinkSelector.isEmpty {
                            vm.scrapeCatalog(autoOpenReader: true)
                        }
                    } label: {
                        Image(systemName: "checkmark")
                    }
                }
            }
            .confirmationDialog(
                "请选择操作",
                isPresented: Binding(
                    get: { markerActionField != nil },
                    set: { if !$0 { markerActionField = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let field = markerActionField {
                    Button("查看标记") {
                        showReaderModeConfig = false
                        vm.highlightSelector(vm.rule.selector(for: field))
                    }
                    Button("重新标记") {
                        showReaderModeConfig = false
                        vm.startMarking(field: field)
                    }
                    Button("删除标记", role: .destructive) {
                        vm.clearMarker(for: field)
                    }
                    Button("取消", role: .cancel) {}
                }
            }
        }
    }

    private func markerRow(field: PickField, hint: String) -> some View {
        let marked = !vm.rule.selector(for: field).isEmpty
        return Button {
            if marked {
                markerActionField = field
            } else {
                showReaderModeConfig = false
                vm.startMarking(field: field)
            }
        } label: {
            HStack {
                Text(field.rawValue)
                    .foregroundColor(.primary)
                Spacer()
                Text(marked ? "已标记" : hint)
                    .font(.subheadline)
                    .foregroundColor(marked ? .primary : .secondary)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 第 4 步：高性能目录与导出页（LazyVStack，彻底不卡）
    private var resultListView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                // 书籍简介卡片
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(vm.book.title.isEmpty ? "（未命名书籍）" : vm.book.title)
                            .font(.headline)
                        Spacer()
                        Button {
                            showReaderModeConfig = true
                        } label: {
                            Label("规则", systemImage: "slider.horizontal.3")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                    if !vm.book.author.isEmpty {
                        Text(vm.book.author)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    if !vm.book.intro.isEmpty {
                        Text(vm.book.intro)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(3)
                    }
                    HStack(spacing: 10) {
                        Button(vm.isInBookshelf() ? "更新书架" : "加入书架") {
                            vm.saveCurrentBookToBookshelf()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        Button("导出 TXT") {
                            if let url = vm.exportTXTURL() { exportItem = ExportFileItem(url: url) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("导出 JSON") {
                            if let url = vm.exportJSONURL() { exportItem = ExportFileItem(url: url) }
                        }
                        .buttonStyle(.bordered)
                    }
                    HStack(spacing: 6) {
                        Text("预加载后续").font(.caption)
                        TextField("5", value: $vm.preloadAheadCount, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .frame(width: 52)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                        Text("章 · 每章延迟").font(.caption)
                        TextField("1.0", value: $vm.preloadDelaySeconds, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.center)
                            .frame(width: 48)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                        Text("秒（防风控）").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)

                Text("章节列表（已缓存 \(vm.fetchedURLs.count)/\(vm.book.chapters.count)）")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal)

                // 轻量化行列表：仅读元数据与 fetchedURLs 集合，滑动丝滑不卡
                LazyVStack(spacing: 0) {
                    ForEach(Array(vm.book.chapters.enumerated()), id: \.element.id) { idx, chapter in
                        ChapterRowButton(
                            index: chapter.index,
                            title: chapter.title,
                            isFetched: vm.fetchedURLs.contains(chapter.url),
                            hasError: vm.errorURLs[chapter.url] != nil
                        ) {
                            vm.openChapterForReading(at: idx)
                            showFullReader = true
                        }
                        Divider().padding(.leading, 16)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .padding(.top, 12)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - 第 5 步：关于
    private var aboutView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    if let blogURL = URL(string: "https://383842.xyz") {
                        Link(destination: blogURL) {
                            HStack {
                                Text("反馈：作者博客")
                                    .font(.body)
                                    .foregroundColor(.primary)
                                Spacer()
                                Image(systemName: "arrow.up.right.square")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                    }
                }
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
            .padding(.top, 12)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - 默认首页：书架（持久化保存，打开即直达）
    private var bookshelfHomeView: some View {
        NavigationStack {
            Group {
                if vm.bookshelf.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary)
                        Text("书架还是空的")
                            .font(.headline)
                            .foregroundColor(.primary)
                        Text("点击下方按钮进入网页解析，抓取目录后点「加入书架」即可在此秒开续读")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 36)
                        Button {
                            showParserWorkspace = true
                        } label: {
                            Label("打开网页解析小说", systemImage: "globe")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                } else {
                    List {
                        ForEach(vm.bookshelf) { item in
                            HStack(spacing: 12) {
                                Button {
                                    vm.openFromBookshelf(item)
                                    vm.openChapterForReading(at: item.lastChapterIndex)
                                    showFullReader = true
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(item.book.title.isEmpty ? "（未命名书籍）" : item.book.title)
                                            .font(.headline)
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        HStack {
                                            Text(item.book.author.isEmpty ? item.domain : item.book.author)
                                            Spacer()
                                            Text("第 \(item.lastChapterIndex + 1)/\(item.book.chapters.count) 章 · 已缓存 \(item.cachedCount)")
                                        }
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    }
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    Button {
                                        vm.openFromBookshelf(item)
                                        vm.openChapterForReading(at: item.lastChapterIndex)
                                        showFullReader = true
                                    } label: {
                                        Label("继续阅读", systemImage: "book")
                                    }
                                    Button {
                                        vm.openFromBookshelf(item)
                                        vm.switchStep(.result)
                                        showParserWorkspace = true
                                    } label: {
                                        Label("目录与导出", systemImage: "list.bullet")
                                    }
                                    Button(role: .destructive) {
                                        vm.removeFromBookshelf(item)
                                    } label: {
                                        Label("移出书架", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.title3)
                                        .foregroundColor(.secondary)
                                        .padding(.leading, 4)
                                }
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                vm.removeFromBookshelf(vm.bookshelf[idx])
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("书架")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showParserWorkspace = true
                    } label: {
                        Label("网页解析", systemImage: "plus")
                    }
                }
            }
        }
    }
}

private struct ChapterRowButton: View {
    let index: Int
    let title: String
    let isFetched: Bool
    let hasError: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text("\(index). \(title)")
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer()
                if isFetched {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                } else if hasError {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                } else {
                    Image(systemName: "arrow.down.circle").foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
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
