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

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            urlBar
            stepTabs
            if vm.step == .result {
                resultListView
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
                    Stepper("预读 \(vm.preloadAheadCount) 章", value: $vm.preloadAheadCount, in: 1...30)
                        .font(.caption)
                        .fixedSize()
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
                            Button("进入阅读模式") { vm.switchStep(.result) }
                                .buttonStyle(.bordered)
                        }
                    case .result:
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
                        Button("导出 TXT") {
                            if let url = vm.exportTXTURL() { exportItem = ExportFileItem(url: url) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("导出 JSON") {
                            if let url = vm.exportJSONURL() { exportItem = ExportFileItem(url: url) }
                        }
                        .buttonStyle(.bordered)
                    }
                    Stepper("阅读时自动预加载后续 \(vm.preloadAheadCount) 章", value: $vm.preloadAheadCount, in: 1...30)
                        .font(.caption)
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

// MARK: - 纯净阅读器 + 左侧滑出目录抽屉（对标参考图 7）
private struct CleanReaderView: View {
    @ObservedObject var vm: NovelParserViewModel
    let onClose: () -> Void

    @State private var showControls = true
    @State private var showCatalogDrawer = false
    @State private var reverseCatalog = false
    @State private var fontSize: Double = 18
    @State private var theme: ReaderTheme = .paper

    private var bgColor: Color {
        switch theme {
        case .paper: return Color(red: 0.96, green: 0.94, blue: 0.89)
        case .green: return Color(red: 0.80, green: 0.91, blue: 0.81)
        case .gray: return Color(red: 0.82, green: 0.83, blue: 0.84)
        case .night: return Color(red: 0.11, green: 0.11, blue: 0.12)
        }
    }

    private var fgColor: Color {
        theme == .night ? Color(white: 0.82) : Color(red: 0.16, green: 0.16, blue: 0.17)
    }

    private var currentTitle: String {
        guard vm.book.chapters.indices.contains(vm.activeReaderIndex) else { return "阅读" }
        return vm.book.chapters[vm.activeReaderIndex].title
    }

    var body: some View {
        ZStack(alignment: .leading) {
            bgColor.ignoresSafeArea()

            // 正文滚动区
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(currentTitle)
                            .font(.title3.weight(.bold))
                            .foregroundColor(fgColor)
                            .id("top")

                        if vm.isFetchingSingleChapter && vm.activeReaderText.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在抓取本章正文…")
                                    .font(.subheadline)
                                    .foregroundColor(fgColor.opacity(0.7))
                            }
                            .padding(.top, 40)
                        } else if let err = vm.activeReaderError, vm.activeReaderText.isEmpty {
                            VStack(spacing: 12) {
                                Text(err).foregroundColor(fgColor.opacity(0.8))
                                Button("重试抓取") { vm.openChapterForReading(at: vm.activeReaderIndex) }
                                    .buttonStyle(.borderedProminent)
                            }
                            .padding(.top, 40)
                        } else {
                            Text(vm.activeReaderText)
                                .font(.system(size: fontSize))
                                .lineSpacing(fontSize * 0.45)
                                .foregroundColor(fgColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        // 章末快捷翻页按钮
                        HStack(spacing: 12) {
                            Button("上一章") {
                                vm.openChapterForReading(at: vm.activeReaderIndex - 1)
                                proxy.scrollTo("top", anchor: .top)
                            }
                            .buttonStyle(.bordered)
                            .disabled(vm.activeReaderIndex <= 0)

                            Spacer()

                            Button("下一章") {
                                vm.openChapterForReading(at: vm.activeReaderIndex + 1)
                                proxy.scrollTo("top", anchor: .top)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(vm.activeReaderIndex >= vm.book.chapters.count - 1)
                        }
                        .padding(.top, 24)
                        .padding(.bottom, 60)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 64)
                }
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                }
            }

            // 顶部 & 底部控制条
            if showControls && !showCatalogDrawer {
                VStack {
                    HStack {
                        Button {
                            withAnimation(.easeOut(duration: 0.22)) { showCatalogDrawer = true }
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 18))
                        }
                        Spacer()
                        Text(currentTitle)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .semibold))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial)

                    Spacer()

                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            ForEach(ReaderTheme.allCases) { t in
                                Button(t.rawValue) { theme = t }
                                    .font(.caption.weight(theme == t ? .bold : .regular))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(theme == t ? Color.blue : Color.gray.opacity(0.2), in: Capsule())
                                    .foregroundColor(theme == t ? .white : .primary)
                            }
                            Spacer()
                            Button("A-") { fontSize = max(14, fontSize - 1) }
                                .font(.subheadline.weight(.semibold))
                            Button("A+") { fontSize = min(28, fontSize + 1) }
                                .font(.subheadline.weight(.semibold))
                        }
                        HStack {
                            Button("上一章") { vm.openChapterForReading(at: vm.activeReaderIndex - 1) }
                                .disabled(vm.activeReaderIndex <= 0)
                            Spacer()
                            Text("第 \(vm.activeReaderIndex + 1)/\(vm.book.chapters.count) 章")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("下一章") { vm.openChapterForReading(at: vm.activeReaderIndex + 1) }
                                .disabled(vm.activeReaderIndex >= vm.book.chapters.count - 1)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .padding(14)
                    .background(.ultraThinMaterial)
                }
            }

            // 左侧滑出目录抽屉（对标参考图 7）
            if showCatalogDrawer {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeIn(duration: 0.2)) { showCatalogDrawer = false }
                    }

                VStack(spacing: 0) {
                    HStack {
                        Text("目录")
                            .font(.headline)
                        Spacer()
                        Button(reverseCatalog ? "倒序" : "正序") {
                            reverseCatalog.toggle()
                        }
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    }
                    .padding()

                    Divider()

                    let displayed = reverseCatalog
                        ? Array(vm.book.chapters.enumerated().reversed())
                        : Array(vm.book.chapters.enumerated())

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(displayed, id: \.element.id) { idx, ch in
                                Button {
                                    vm.openChapterForReading(at: idx)
                                    withAnimation(.easeIn(duration: 0.2)) { showCatalogDrawer = false }
                                } label: {
                                    HStack {
                                        Text(ch.title)
                                            .font(.subheadline)
                                            .lineLimit(1)
                                            .foregroundColor(idx == vm.activeReaderIndex ? .blue : .primary)
                                        Spacer()
                                        if vm.fetchedURLs.contains(ch.url) {
                                            Circle()
                                                .fill(Color.green.opacity(0.8))
                                                .frame(width: 6, height: 6)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .background(idx == vm.activeReaderIndex ? Color.blue.opacity(0.1) : Color.clear)
                                }
                                .buttonStyle(.plain)
                                Divider().padding(.leading, 16)
                            }
                        }
                    }
                }
                .frame(width: 300)
                .background(Color(.systemBackground))
                .ignoresSafeArea(edges: .bottom)
                .transition(.move(edge: .leading))
            }
        }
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
