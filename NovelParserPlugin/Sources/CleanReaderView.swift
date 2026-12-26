import SwiftUI
import AVFoundation
import UIKit

// MARK: - 真实分页引擎（按当前屏幕尺寸与排版参数精确切分章节为多页）
private enum TextPaginator {
    static func paginate(
        paragraphs: [String],
        title: String,
        size: CGSize,
        fontSize: Double,
        lineSpacing: Double,
        paragraphSpacing: Double,
        horizontalPadding: Double,
        bold: Bool
    ) -> [[String]] {
        let usableWidth = max(120, size.width - horizontalPadding * 2)
        // 预留顶部/底部安全边距与页脚高度
        let usableHeight = max(200, size.height - 130)

        let bodyFont = UIFont.systemFont(ofSize: CGFloat(fontSize), weight: bold ? .semibold : .regular)
        let titleFont = UIFont.systemFont(ofSize: CGFloat(fontSize + 3), weight: .bold)

        let style = NSMutableParagraphStyle()
        style.lineSpacing = CGFloat(lineSpacing)
        style.lineBreakMode = .byWordWrapping

        let bodyAttrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .paragraphStyle: style]
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: titleFont, .paragraphStyle: style]

        func measureHeight(_ text: String, attrs: [NSAttributedString.Key: Any]) -> CGFloat {
            let rect = (text as NSString).boundingRect(
                with: CGSize(width: usableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs,
                context: nil
            )
            return ceil(rect.height)
        }

        var pages: [[String]] = []
        var currentPage: [String] = []
        // 第一页给标题预留高度
        var usedHeight: CGFloat = measureHeight(title, attrs: titleAttrs) + 20

        let gap = CGFloat(paragraphSpacing)

        for paragraph in paragraphs {
            let pHeight = measureHeight(paragraph, attrs: bodyAttrs)

            // 如果单段本身超过整页，按字符切分避免截断
            if pHeight > usableHeight && paragraph.count > 40 {
                if !currentPage.isEmpty {
                    pages.append(currentPage)
                    currentPage = []
                    usedHeight = 0
                }
                var remaining = paragraph[...]
                while !remaining.isEmpty {
                    let avail = max(CGFloat(fontSize * 2), usableHeight - usedHeight)
                    let splitIdx = findSplitIndex(in: remaining, maxHeight: avail, width: usableWidth, attrs: bodyAttrs)
                    let chunk = String(remaining[remaining.startIndex..<splitIdx])
                    currentPage.append(chunk)
                    pages.append(currentPage)
                    currentPage = []
                    usedHeight = 0
                    remaining = remaining[splitIdx...]
                }
                continue
            }

            if !currentPage.isEmpty && usedHeight + gap + pHeight > usableHeight {
                pages.append(currentPage)
                currentPage = [paragraph]
                usedHeight = pHeight
            } else {
                usedHeight += (currentPage.isEmpty ? 0 : gap) + pHeight
                currentPage.append(paragraph)
            }
        }

        if !currentPage.isEmpty {
            pages.append(currentPage)
        }
        return pages.isEmpty ? [[]] : pages
    }

    private static func findSplitIndex(
        in slice: Substring,
        maxHeight: CGFloat,
        width: CGFloat,
        attrs: [NSAttributedString.Key: Any]
    ) -> Substring.Index {
        let count = slice.count
        var low = 1
        var high = count
        var best = 1
        while low <= high {
            let mid = (low + high) / 2
            let endIdx = slice.index(slice.startIndex, offsetBy: mid)
            let candidate = String(slice[slice.startIndex..<endIdx])
            let rect = (candidate as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs,
                context: nil
            )
            if rect.height <= maxHeight {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return slice.index(slice.startIndex, offsetBy: max(1, min(best, count)))
    }
}

// MARK: - 系统原生语音朗读（对标 Legado 听书，零第三方依赖）
@MainActor
private final class NovelSpeechReader: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    @Published var isSpeaking = false
    @Published var isPaused = false
    var onFinishedChapter: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(text: String, rate: Float) {
        stop()
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = max(0.3, min(0.7, rate))
        synthesizer.speak(utterance)
        isSpeaking = true
        isPaused = false
    }

    func togglePause() {
        if synthesizer.isPaused {
            synthesizer.continueSpeaking()
            isPaused = false
        } else if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .word)
            isPaused = true
        }
    }

    func stop() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
        isPaused = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.isSpeaking {
                self.isSpeaking = false
                self.isPaused = false
                self.onFinishedChapter?()
            }
        }
    }
}

// MARK: - 纯净阅读器（真实分页 + 九宫格点击区域设置 + 目录/书签抽屉 + 听书 + 净化 + 搜索 + OCR）
public struct CleanReaderView: View {
    @ObservedObject var vm: NovelParserViewModel
    let onClose: () -> Void

    @StateObject private var speech = NovelSpeechReader()
    @State private var showControls = false
    @State private var showCatalogDrawer = false
    @State private var drawerTab = 0
    @State private var reverseCatalog = false
    @State private var showTypographyPanel = false
    @State private var showReplaceRulesSheet = false
    @State private var showClickZoneSheet = false
    @State private var showSearchSheet = false
    @State private var searchQuery = ""
    @State private var sleepMinutesRemaining: Int = 0
    @State private var sleepTimerTask: Task<Void, Never>?

    // 真实分页状态
    @State private var currentPageIndex: Int = 0
    @State private var goToLastPageOnLoad: Bool = false

    public init(vm: NovelParserViewModel, onClose: @escaping () -> Void) {
        self.vm = vm
        self.onClose = onClose
    }

    private var bgColor: Color {
        switch vm.readerSettings.theme {
        case .paper: return Color(red: 0.96, green: 0.94, blue: 0.89)
        case .parchment: return Color(red: 0.92, green: 0.87, blue: 0.75)
        case .green: return Color(red: 0.80, green: 0.91, blue: 0.81)
        case .gray: return Color(red: 0.84, green: 0.85, blue: 0.86)
        case .night: return Color(red: 0.11, green: 0.11, blue: 0.12)
        }
    }

    private var fgColor: Color {
        vm.readerSettings.theme == .night ? Color(white: 0.82) : Color(red: 0.16, green: 0.16, blue: 0.17)
    }

    private var currentTitle: String {
        guard vm.book.chapters.indices.contains(vm.activeReaderIndex) else { return "阅读" }
        return vm.book.chapters[vm.activeReaderIndex].title
    }

    public var body: some View {
        GeometryReader { geo in
            let paragraphs = vm.readerSettings.paragraphs(from: vm.activeReaderText, rules: vm.replaceRules)
            let pages = TextPaginator.paginate(
                paragraphs: paragraphs,
                title: currentTitle,
                size: geo.size,
                fontSize: vm.readerSettings.fontSize,
                lineSpacing: vm.readerSettings.lineSpacing,
                paragraphSpacing: vm.readerSettings.paragraphSpacing,
                horizontalPadding: vm.readerSettings.horizontalPadding,
                bold: vm.readerSettings.boldText
            )
            let safePage = max(0, min(pages.count - 1, currentPageIndex))

            ZStack(alignment: .leading) {
                bgColor.ignoresSafeArea()

                if vm.readerSettings.pageMode == .tapPage {
                    // 真实分页模式 + 九宫格点击区域
                    pagedContentView(pages: pages, safePage: safePage)
                        .overlay {
                            if !showControls && !showCatalogDrawer {
                                clickZoneOverlay(totalPages: pages.count)
                            }
                        }
                } else {
                    // 连续滚动模式 + 九宫格点击呼出菜单/翻章
                    scrollContentView(paragraphs: paragraphs)
                }

                // 顶部 & 底部控制栏
                if showControls && !showCatalogDrawer {
                    controlsOverlay(currentPage: safePage, totalPages: pages.count)
                }

                // 左侧滑出目录 / 书签抽屉
                if showCatalogDrawer {
                    catalogDrawerOverlay
                }
            }
            .onChange(of: vm.activeReaderText) { _ in
                if goToLastPageOnLoad {
                    let nextPages = TextPaginator.paginate(
                        paragraphs: vm.readerSettings.paragraphs(from: vm.activeReaderText, rules: vm.replaceRules),
                        title: currentTitle,
                        size: geo.size,
                        fontSize: vm.readerSettings.fontSize,
                        lineSpacing: vm.readerSettings.lineSpacing,
                        paragraphSpacing: vm.readerSettings.paragraphSpacing,
                        horizontalPadding: vm.readerSettings.horizontalPadding,
                        bold: vm.readerSettings.boldText
                    )
                    currentPageIndex = max(0, nextPages.count - 1)
                    goToLastPageOnLoad = false
                }
            }
        }
        .sheet(isPresented: $showReplaceRulesSheet) {
            ReplaceRulesSheet(rules: $vm.replaceRules)
        }
        .sheet(isPresented: $showClickZoneSheet) {
            ClickZoneSettingsSheet(config: $vm.readerSettings.clickZones)
        }
        .sheet(isPresented: $showSearchSheet) {
            inBookSearchSheet
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = vm.readerSettings.keepScreenAwake
            speech.onFinishedChapter = {
                if vm.activeReaderIndex + 1 < vm.book.chapters.count {
                    goToLastPageOnLoad = false
                    currentPageIndex = 0
                    vm.openChapterForReading(at: vm.activeReaderIndex + 1)
                }
            }
        }
        .onChange(of: vm.readerSettings.keepScreenAwake) { val in
            UIApplication.shared.isIdleTimerDisabled = val
        }
        .onDisappear {
            speech.stop()
            sleepTimerTask?.cancel()
            vm.persistCacheIfInBookshelf()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: - 分页正文视图
    private func pagedContentView(pages: [[String]], safePage: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部细页眉
            HStack {
                Text(currentTitle)
                    .font(.caption2)
                    .foregroundColor(fgColor.opacity(0.55))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, vm.readerSettings.horizontalPadding)
            .padding(.top, 14)
            .padding(.bottom, 8)

            // 正文页内容
            Group {
                if vm.isFetchingSingleChapter && vm.activeReaderText.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(vm.readerSettings.enableImageOCR ? "正在抓取本章（支持图片 OCR）…" : "正在抓取本章正文…")
                            .font(.subheadline)
                            .foregroundColor(fgColor.opacity(0.7))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let err = vm.activeReaderError, vm.activeReaderText.isEmpty {
                    VStack(spacing: 12) {
                        Text(err).foregroundColor(fgColor.opacity(0.8))
                        Button("重试抓取") { vm.openChapterForReading(at: vm.activeReaderIndex) }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: vm.readerSettings.paragraphSpacing) {
                        if safePage == 0 {
                            Text(currentTitle)
                                .font(.system(size: vm.readerSettings.fontSize + 3, weight: .bold))
                                .foregroundColor(fgColor)
                                .padding(.bottom, 6)
                        }
                        ForEach(Array(pages[safePage].enumerated()), id: \.offset) { _, p in
                            Text(p)
                                .font(.system(size: vm.readerSettings.fontSize, weight: vm.readerSettings.boldText ? .semibold : .regular))
                                .lineSpacing(vm.readerSettings.lineSpacing)
                                .foregroundColor(fgColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, vm.readerSettings.horizontalPadding)
                }
            }

            // 底部细页脚（页码 / 章节进度）
            HStack {
                Text("\(vm.activeReaderIndex + 1)/\(vm.book.chapters.count) 章")
                    .font(.caption2)
                    .foregroundColor(fgColor.opacity(0.5))
                Spacer()
                Text("第 \(safePage + 1) / \(pages.count) 页")
                    .font(.caption2)
                    .foregroundColor(fgColor.opacity(0.5))
            }
            .padding(.horizontal, vm.readerSettings.horizontalPadding)
            .padding(.bottom, 14)
        }
    }

    // MARK: - 滚动正文视图
    private func scrollContentView(paragraphs: [String]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: vm.readerSettings.paragraphSpacing) {
                    Text(currentTitle)
                        .font(.system(size: vm.readerSettings.fontSize + 3, weight: .bold))
                        .foregroundColor(fgColor)
                        .padding(.bottom, 6)
                        .id("top")

                    if vm.isFetchingSingleChapter && vm.activeReaderText.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(vm.readerSettings.enableImageOCR ? "正在抓取本章（支持图片 OCR）…" : "正在抓取本章正文…")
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
                        ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, p in
                            Text(p)
                                .font(.system(size: vm.readerSettings.fontSize, weight: vm.readerSettings.boldText ? .semibold : .regular))
                                .lineSpacing(vm.readerSettings.lineSpacing)
                                .foregroundColor(fgColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    HStack(spacing: 12) {
                        Button("上一章") {
                            speech.stop()
                            currentPageIndex = 0
                            vm.openChapterForReading(at: vm.activeReaderIndex - 1)
                            proxy.scrollTo("top", anchor: .top)
                        }
                        .buttonStyle(.bordered)
                        .disabled(vm.activeReaderIndex <= 0)

                        Spacer()

                        Button("下一章") {
                            speech.stop()
                            currentPageIndex = 0
                            vm.openChapterForReading(at: vm.activeReaderIndex + 1)
                            proxy.scrollTo("top", anchor: .top)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(vm.activeReaderIndex >= vm.book.chapters.count - 1)
                    }
                    .padding(.top, 24)
                    .padding(.bottom, 80)
                }
                .padding(.horizontal, vm.readerSettings.horizontalPadding)
                .padding(.vertical, 52)
            }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if showTypographyPanel {
                        showTypographyPanel = false
                    } else {
                        showControls.toggle()
                    }
                }
            }
            .onChange(of: vm.activeReaderIndex) { _ in
                proxy.scrollTo("top", anchor: .top)
            }
        }
    }

    // MARK: - 九宫格点击热区
    private func clickZoneOverlay(totalPages: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { col in
                        let idx = row * 3 + col
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                handleZoneAction(vm.readerSettings.clickZones.action(at: idx), totalPages: totalPages)
                            }
                    }
                }
            }
        }
        .ignoresSafeArea()
    }

    private func handleZoneAction(_ action: ClickZoneAction, totalPages: Int) {
        switch action {
        case .none:
            break
        case .menu:
            withAnimation(.easeInOut(duration: 0.2)) { showControls = true }
        case .nextPage:
            if currentPageIndex + 1 < totalPages {
                currentPageIndex += 1
            } else if vm.activeReaderIndex + 1 < vm.book.chapters.count {
                speech.stop()
                goToLastPageOnLoad = false
                currentPageIndex = 0
                vm.openChapterForReading(at: vm.activeReaderIndex + 1)
            }
        case .prevPage:
            if currentPageIndex > 0 {
                currentPageIndex -= 1
            } else if vm.activeReaderIndex > 0 {
                speech.stop()
                goToLastPageOnLoad = true
                vm.openChapterForReading(at: vm.activeReaderIndex - 1)
            }
        case .nextChapter:
            if vm.activeReaderIndex + 1 < vm.book.chapters.count {
                speech.stop()
                goToLastPageOnLoad = false
                currentPageIndex = 0
                vm.openChapterForReading(at: vm.activeReaderIndex + 1)
            }
        case .prevChapter:
            if vm.activeReaderIndex > 0 {
                speech.stop()
                goToLastPageOnLoad = false
                currentPageIndex = 0
                vm.openChapterForReading(at: vm.activeReaderIndex - 1)
            }
        case .catalog:
            drawerTab = 0
            withAnimation(.easeOut(duration: 0.22)) { showCatalogDrawer = true }
        case .tts:
            if speech.isSpeaking {
                speech.togglePause()
            } else {
                let text = vm.readerSettings.formatText(vm.activeReaderText, rules: vm.replaceRules)
                speech.speak(text: currentTitle + "\n" + text, rate: vm.readerSettings.speechRate)
            }
        case .bookmark:
            vm.toggleBookmark(at: vm.activeReaderIndex)
        case .search:
            showSearchSheet = true
        }
    }

    // MARK: - 顶部 & 底部控制栏
    private func controlsOverlay(currentPage: Int, totalPages: Int) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button {
                    withAnimation(.easeOut(duration: 0.22)) { showCatalogDrawer = true }
                } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 18))
                }
                Spacer()
                Text(currentTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Button {
                    handleZoneAction(.tts, totalPages: totalPages)
                } label: {
                    Image(systemName: speech.isSpeaking ? (speech.isPaused ? "play.circle.fill" : "pause.circle.fill") : "headphones")
                        .font(.system(size: 18))
                }
                Button { showSearchSheet = true } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 16))
                }
                Button { vm.toggleBookmark(at: vm.activeReaderIndex) } label: {
                    Image(systemName: vm.isBookmarked(at: vm.activeReaderIndex) ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 17))
                        .foregroundColor(vm.isBookmarked(at: vm.activeReaderIndex) ? .orange : .primary)
                }
                Button { vm.forceRefetchCurrentChapter() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 16))
                }
                Button {
                    speech.stop()
                    sleepTimerTask?.cancel()
                    vm.persistCacheIfInBookshelf()
                    onClose()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)

            // 点击空白处收回控制栏
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if showTypographyPanel {
                            showTypographyPanel = false
                        } else {
                            showControls = false
                        }
                    }
                }

            if showTypographyPanel {
                typographyPanel
            }

            if speech.isSpeaking {
                HStack(spacing: 12) {
                    Image(systemName: "waveform").foregroundColor(.blue)
                    Text("语速").font(.caption)
                    Slider(value: $vm.readerSettings.speechRate, in: 0.35...0.65)
                    Menu(sleepMinutesRemaining > 0 ? "定时\(sleepMinutesRemaining)m" : "定时") {
                        Button("不定时") { startSleepTimer(minutes: 0) }
                        Button("15 分钟") { startSleepTimer(minutes: 15) }
                        Button("30 分钟") { startSleepTimer(minutes: 30) }
                        Button("60 分钟") { startSleepTimer(minutes: 60) }
                    }
                    .font(.caption.weight(.medium))
                    Button("停止") {
                        sleepTimerTask?.cancel()
                        sleepMinutesRemaining = 0
                        speech.stop()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.red)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
            }

            VStack(spacing: 10) {
                if vm.book.chapters.count > 1 {
                    HStack(spacing: 10) {
                        Button("上一章") {
                            speech.stop()
                            currentPageIndex = 0
                            vm.openChapterForReading(at: vm.activeReaderIndex - 1)
                        }
                        .disabled(vm.activeReaderIndex <= 0)
                        .font(.caption.weight(.medium))

                        Slider(
                            value: Binding(
                                get: { Double(vm.activeReaderIndex) },
                                set: { vm.activeReaderIndex = Int($0) }
                            ),
                            in: 0...Double(max(1, vm.book.chapters.count - 1)),
                            step: 1
                        ) { editing in
                            if !editing {
                                speech.stop()
                                currentPageIndex = 0
                                vm.openChapterForReading(at: vm.activeReaderIndex)
                            }
                        }

                        Button("下一章") {
                            speech.stop()
                            currentPageIndex = 0
                            vm.openChapterForReading(at: vm.activeReaderIndex + 1)
                        }
                        .disabled(vm.activeReaderIndex >= vm.book.chapters.count - 1)
                        .font(.caption.weight(.medium))
                    }
                }

                HStack {
                    Button {
                        drawerTab = 0
                        withAnimation(.easeOut(duration: 0.22)) { showCatalogDrawer = true }
                    } label: { Label("目录", systemImage: "list.bullet") }
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { showTypographyPanel.toggle() }
                    } label: { Label("排版", systemImage: "slider.horizontal.3") }
                    Spacer()
                    Button { showReplaceRulesSheet = true } label: {
                        Label("净化", systemImage: "wand.and.stars")
                    }
                    Spacer()
                    Button { showClickZoneSheet = true } label: {
                        Label("区域", systemImage: "square.grid.3x3")
                    }
                }
                .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }

    // MARK: - 左侧目录 / 书签抽屉
    private var catalogDrawerOverlay: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.3)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeIn(duration: 0.2)) { showCatalogDrawer = false }
                }

            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $drawerTab) {
                        Text("目录").tag(0)
                        Text("书签").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 140)
                    Spacer()
                    if drawerTab == 0 {
                        Button(reverseCatalog ? "倒序" : "正序") { reverseCatalog.toggle() }
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                .padding()
                Divider()

                if drawerTab == 0 {
                    let displayed = reverseCatalog
                        ? Array(vm.book.chapters.enumerated().reversed())
                        : Array(vm.book.chapters.enumerated())

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(displayed, id: \.element.id) { idx, ch in
                                Button {
                                    speech.stop()
                                    currentPageIndex = 0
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
                                            Circle().fill(Color.green.opacity(0.85)).frame(width: 6, height: 6)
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
                } else {
                    if vm.bookmarks.isEmpty {
                        Text("暂无书签，点击右上角书签图标即可添加")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding()
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(vm.bookmarks) { bm in
                                    Button {
                                        speech.stop()
                                        currentPageIndex = 0
                                        vm.openChapterForReading(at: bm.chapterIndex)
                                        withAnimation(.easeIn(duration: 0.2)) { showCatalogDrawer = false }
                                    } label: {
                                        HStack {
                                            Image(systemName: "bookmark.fill").foregroundColor(.orange).font(.caption)
                                            Text(bm.chapterTitle).font(.subheadline).lineLimit(1)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 12)
                                    }
                                    .buttonStyle(.plain)
                                    Divider().padding(.leading, 16)
                                }
                            }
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

    // MARK: - 排版面板
    private var typographyPanel: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                ForEach(ReaderTheme.allCases) { t in
                    Button(t.rawValue) { vm.readerSettings.theme = t }
                        .font(.caption.weight(vm.readerSettings.theme == t ? .bold : .regular))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(vm.readerSettings.theme == t ? Color.blue : Color.gray.opacity(0.2), in: Capsule())
                        .foregroundColor(vm.readerSettings.theme == t ? .white : .primary)
                }
            }

            HStack {
                Text("字号 \(Int(vm.readerSettings.fontSize))").font(.caption).frame(width: 58, alignment: .leading)
                Slider(value: $vm.readerSettings.fontSize, in: 14...30, step: 1)
            }
            HStack {
                Text("行距 \(Int(vm.readerSettings.lineSpacing))").font(.caption).frame(width: 58, alignment: .leading)
                Slider(value: $vm.readerSettings.lineSpacing, in: 4...20, step: 1)
            }
            HStack {
                Text("段距 \(Int(vm.readerSettings.paragraphSpacing))").font(.caption).frame(width: 58, alignment: .leading)
                Slider(value: $vm.readerSettings.paragraphSpacing, in: 4...26, step: 1)
            }
            HStack {
                Text("边距 \(Int(vm.readerSettings.horizontalPadding))").font(.caption).frame(width: 58, alignment: .leading)
                Slider(value: $vm.readerSettings.horizontalPadding, in: 12...40, step: 2)
            }

            HStack(spacing: 10) {
                Picker("", selection: $vm.readerSettings.scriptMode) {
                    ForEach(ChineseScriptMode.allCases) { m in Text(m.rawValue).tag(m) }
                }
                .pickerStyle(.segmented)
                .frame(width: 112)

                Toggle("缩进", isOn: $vm.readerSettings.firstLineIndent).font(.caption).fixedSize()
                Toggle("加粗", isOn: $vm.readerSettings.boldText).font(.caption).fixedSize()
                Toggle("常亮", isOn: $vm.readerSettings.keepScreenAwake).font(.caption).fixedSize()
            }

            HStack(spacing: 10) {
                Text("翻页").font(.caption)
                Picker("", selection: $vm.readerSettings.pageMode) {
                    ForEach(ReaderPageMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 165)

                Button("点击区域") {
                    showClickZoneSheet = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)

                Spacer()

                Toggle("OCR", isOn: $vm.readerSettings.enableImageOCR).font(.caption).fixedSize()
            }
        }
        .padding(14)
        .background(.ultraThinMaterial)
    }

    private func startSleepTimer(minutes: Int) {
        sleepTimerTask?.cancel()
        sleepMinutesRemaining = minutes
        guard minutes > 0 else { return }
        sleepTimerTask = Task { @MainActor in
            var remaining = minutes
            while remaining > 0 && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                remaining -= 1
                sleepMinutesRemaining = remaining
            }
            if !Task.isCancelled { speech.stop() }
        }
    }

    private var inBookSearchSheet: some View {
        let hits = vm.searchCachedChapters(query: searchQuery)
        return NavigationStack {
            List {
                if searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("输入关键词搜索已缓存章节内容").font(.caption).foregroundColor(.secondary)
                } else if hits.isEmpty {
                    Text("未找到匹配内容").font(.caption).foregroundColor(.secondary)
                } else {
                    ForEach(hits) { hit in
                        Button {
                            speech.stop()
                            currentPageIndex = 0
                            vm.openChapterForReading(at: hit.chapterIndex)
                            showSearchSheet = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(hit.chapterTitle).font(.subheadline.weight(.medium)).foregroundColor(.primary)
                                Text(hit.snippet).font(.caption).foregroundColor(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchQuery, prompt: "搜索已缓存章节")
            .navigationTitle("书内搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showSearchSheet = false }
                }
            }
        }
    }
}

// MARK: - 九宫格点击区域设置（对标 Legado 点击区域设置）
private struct ClickZoneSettingsSheet: View {
    @Binding var config: ClickZoneConfig
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("点击屏幕各区域可触发对应操作（仅在「点击翻页」模式下生效）")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.top, 8)

                VStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(0..<3, id: \.self) { col in
                                let idx = row * 3 + col
                                Menu {
                                    ForEach(ClickZoneAction.allCases) { act in
                                        Button(act.rawValue) {
                                            config.setAction(act, at: idx)
                                        }
                                    }
                                } label: {
                                    VStack(spacing: 6) {
                                        Text(ClickZoneConfig.zoneNames[idx])
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                        Text(config.action(at: idx).rawValue)
                                            .font(.headline)
                                            .foregroundColor(.blue)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
                                            .stroke(Color.blue.opacity(0.25), lineWidth: 1)
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal)
                .frame(maxHeight: .infinity)

                Button("恢复默认布局") {
                    config = ClickZoneConfig()
                }
                .buttonStyle(.bordered)
                .padding(.bottom, 16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("点击区域设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 净化替换规则管理 Sheet（对标 Legado replaceRule）
private struct ReplaceRulesSheet: View {
    @Binding var rules: [ReplaceRule]
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var newPattern = ""
    @State private var newReplacement = ""
    @State private var newIsRegex = false

    var body: some View {
        NavigationStack {
            List {
                Section("添加净化规则") {
                    TextField("规则名称（如：去广告水印）", text: $newName)
                    TextField("匹配内容或正则", text: $newPattern)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("替换为（留空即删除）", text: $newReplacement)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("使用正则表达式", isOn: $newIsRegex)
                    Button("添加规则") {
                        guard !newPattern.isEmpty else { return }
                        rules.insert(
                            ReplaceRule(
                                name: newName.isEmpty ? "自定义规则" : newName,
                                pattern: newPattern,
                                replacement: newReplacement,
                                isRegex: newIsRegex,
                                isEnabled: true
                            ),
                            at: 0
                        )
                        newName = ""; newPattern = ""; newReplacement = ""
                    }
                    .disabled(newPattern.isEmpty)
                }

                Section("已启用规则（阅读与导出 TXT 自动生效）") {
                    ForEach($rules) { $rule in
                        Toggle(isOn: $rule.isEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name).font(.subheadline.weight(.medium))
                                Text(rule.pattern).font(.caption2.monospaced()).foregroundColor(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .onDelete { offsets in
                        rules.remove(atOffsets: offsets)
                    }
                }
            }
            .navigationTitle("净化替换规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
