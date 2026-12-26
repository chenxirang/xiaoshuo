import SwiftUI
import AVFoundation
import UIKit

// MARK: - Color Hex 互转辅助
private extension Color {
    init(hexString: String, fallback: Color = .primary) {
        let cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            self = fallback
            return
        }
        let r = Double((value & 0xFF0000) >> 16) / 255.0
        let g = Double((value & 0x00FF00) >> 8) / 255.0
        let b = Double(value & 0x0000FF) / 255.0
        self = Color(red: r, green: g, blue: b)
    }

    func toHexString() -> String {
        let uiColor = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return "#000000"
        }
        return String(
            format: "#%02X%02X%02X",
            Int(max(0, min(255, round(r * 255)))),
            Int(max(0, min(255, round(g * 255)))),
            Int(max(0, min(255, round(b * 255))))
        )
    }
}

// MARK: - 真实分页引擎（按当前屏幕尺寸与字号/字距/行距/段距精确切分章节为多页）
private enum TextPaginator {
    static func paginate(
        paragraphs: [String],
        title: String,
        size: CGSize,
        fontSize: Double,
        letterSpacing: Double,
        lineSpacing: Double,
        paragraphSpacing: Double,
        horizontalPadding: Double,
        bold: Bool
    ) -> [[String]] {
        let usableWidth = max(120, size.width - horizontalPadding * 2)
        let usableHeight = max(200, size.height - 130)

        let bodyFont = UIFont.systemFont(ofSize: CGFloat(fontSize), weight: bold ? .semibold : .regular)
        let titleFont = UIFont.systemFont(ofSize: CGFloat(fontSize + 3), weight: .bold)

        let style = NSMutableParagraphStyle()
        style.lineSpacing = CGFloat(lineSpacing)
        style.lineBreakMode = .byWordWrapping

        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .paragraphStyle: style,
            .kern: CGFloat(letterSpacing)
        ]
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .paragraphStyle: style
        ]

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
        var usedHeight: CGFloat = measureHeight(title, attrs: titleAttrs) + 20
        let gap = CGFloat(paragraphSpacing)

        for paragraph in paragraphs {
            let pHeight = measureHeight(paragraph, attrs: bodyAttrs)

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

// MARK: - 系统原生语音朗读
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

// MARK: - 仿真翻页 3D 修饰器
private struct PageCurlModifier: ViewModifier {
    let angle: Double
    let anchor: UnitPoint
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(
                .degrees(angle),
                axis: (x: 0, y: 1, z: 0),
                anchor: anchor,
                perspective: 0.45
            )
            .opacity(opacity)
    }
}

// MARK: - 纯净阅读器（真实分页 + 5 种翻页动画 + 微信读书/预设1~5/自定义长按改色 + 界面设置）
public struct CleanReaderView: View {
    @ObservedObject var vm: NovelParserViewModel
    let onClose: () -> Void

    @StateObject private var speech = NovelSpeechReader()
    @State private var showControls = false
    @State private var showCatalogDrawer = false
    @State private var drawerTab = 0
    @State private var reverseCatalog = false
    @State private var showInterfacePanel = false
    @State private var showReplaceRulesSheet = false
    @State private var showClickZoneSheet = false
    @State private var showSearchSheet = false
    @State private var editingTheme: ReaderTheme?
    @State private var searchQuery = ""
    @State private var sleepMinutesRemaining: Int = 0
    @State private var sleepTimerTask: Task<Void, Never>?

    // 真实分页 & 翻页方向状态
    @State private var currentPageIndex: Int = 0
    @State private var goToLastPageOnLoad: Bool = false
    @State private var isPagingForward: Bool = true

    public init(vm: NovelParserViewModel, onClose: @escaping () -> Void) {
        self.vm = vm
        self.onClose = onClose
    }

    private var activeColors: ThemeColorPair {
        vm.readerSettings.colors(for: vm.readerSettings.theme)
    }

    private var bgColor: Color {
        Color(hexString: activeColors.bgHex, fallback: Color(red: 0.95, green: 0.94, blue: 0.92))
    }

    private var fgColor: Color {
        Color(hexString: activeColors.textHex, fallback: Color(white: 0.14))
    }

    private var currentTitle: String {
        guard vm.book.chapters.indices.contains(vm.activeReaderIndex) else { return "阅读" }
        return vm.book.chapters[vm.activeReaderIndex].title
    }

    private var pageTransition: AnyTransition {
        switch vm.readerSettings.pageAnimation {
        case .cover:
            return isPagingForward
                ? .asymmetric(insertion: .move(edge: .trailing), removal: .opacity)
                : .asymmetric(insertion: .opacity, removal: .move(edge: .trailing))
        case .slide:
            return isPagingForward
                ? .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading))
                : .asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing))
        case .simulation:
            return isPagingForward
                ? .asymmetric(
                    insertion: .modifier(
                        active: PageCurlModifier(angle: 70, anchor: .trailing, opacity: 0.25),
                        identity: PageCurlModifier(angle: 0, anchor: .trailing, opacity: 1)
                    ),
                    removal: .modifier(
                        active: PageCurlModifier(angle: -70, anchor: .leading, opacity: 0.2),
                        identity: PageCurlModifier(angle: 0, anchor: .leading, opacity: 1)
                    )
                )
                : .asymmetric(
                    insertion: .modifier(
                        active: PageCurlModifier(angle: -70, anchor: .leading, opacity: 0.25),
                        identity: PageCurlModifier(angle: 0, anchor: .leading, opacity: 1)
                    ),
                    removal: .modifier(
                        active: PageCurlModifier(angle: 70, anchor: .trailing, opacity: 0.2),
                        identity: PageCurlModifier(angle: 0, anchor: .trailing, opacity: 1)
                    )
                )
        case .scroll, .none:
            return .identity
        }
    }

    private func performPageChange(_ updates: () -> Void) {
        switch vm.readerSettings.pageAnimation {
        case .cover:
            withAnimation(.easeOut(duration: 0.26), updates)
        case .slide:
            withAnimation(.easeInOut(duration: 0.25), updates)
        case .simulation:
            withAnimation(.easeInOut(duration: 0.36), updates)
        case .scroll, .none:
            updates()
        }
    }

    public var body: some View {
        GeometryReader { geo in
            let paragraphs = vm.readerSettings.paragraphs(from: vm.activeReaderText, rules: vm.replaceRules)
            let pages = TextPaginator.paginate(
                paragraphs: paragraphs,
                title: currentTitle,
                size: geo.size,
                fontSize: vm.readerSettings.fontSize,
                letterSpacing: vm.readerSettings.letterSpacing,
                lineSpacing: vm.readerSettings.lineSpacing,
                paragraphSpacing: vm.readerSettings.paragraphSpacing,
                horizontalPadding: vm.readerSettings.horizontalPadding,
                bold: vm.readerSettings.boldText
            )
            let safePage = max(0, min(pages.count - 1, currentPageIndex))

            ZStack(alignment: .leading) {
                bgColor.ignoresSafeArea()

                if vm.readerSettings.pageAnimation != .scroll {
                    ZStack {
                        pagedContentView(pages: pages, safePage: safePage)
                            .background(bgColor)
                            .id("\(vm.activeReaderIndex)-\(safePage)")
                            .transition(pageTransition)
                    }
                    .clipped()
                    .overlay {
                        if !showControls && !showCatalogDrawer {
                            clickZoneOverlay(totalPages: pages.count)
                        }
                    }
                } else {
                    scrollContentView(paragraphs: paragraphs)
                }

                if showControls && !showCatalogDrawer {
                    controlsOverlay(currentPage: safePage, totalPages: pages.count)
                }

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
                        letterSpacing: vm.readerSettings.letterSpacing,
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
        .sheet(item: $editingTheme) { theme in
            ThemeColorEditorSheet(
                theme: theme,
                currentPair: vm.readerSettings.colors(for: theme),
                onSave: { newPair in
                    vm.readerSettings.setColors(newPair, for: theme)
                    vm.readerSettings.theme = theme
                },
                onReset: {
                    vm.readerSettings.resetColors(for: theme)
                }
            )
        }
        .sheet(isPresented: $showSearchSheet) {
            inBookSearchSheet
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = vm.readerSettings.keepScreenAwake
            speech.onFinishedChapter = {
                if vm.activeReaderIndex + 1 < vm.book.chapters.count {
                    isPagingForward = true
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
                                .tracking(CGFloat(vm.readerSettings.letterSpacing))
                                .lineSpacing(vm.readerSettings.lineSpacing)
                                .foregroundColor(fgColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, vm.readerSettings.horizontalPadding)
                }
            }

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
                                .tracking(CGFloat(vm.readerSettings.letterSpacing))
                                .lineSpacing(vm.readerSettings.lineSpacing)
                                .foregroundColor(fgColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    HStack(spacing: 12) {
                        Button("上一章") {
                            speech.stop()
                            isPagingForward = false
                            currentPageIndex = 0
                            vm.openChapterForReading(at: vm.activeReaderIndex - 1)
                            proxy.scrollTo("top", anchor: .top)
                        }
                        .buttonStyle(.bordered)
                        .disabled(vm.activeReaderIndex <= 0)

                        Spacer()

                        Button("下一章") {
                            speech.stop()
                            isPagingForward = true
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
                    if showInterfacePanel {
                        showInterfacePanel = false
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
                isPagingForward = true
                performPageChange { currentPageIndex += 1 }
            } else if vm.activeReaderIndex + 1 < vm.book.chapters.count {
                speech.stop()
                isPagingForward = true
                goToLastPageOnLoad = false
                performPageChange {
                    currentPageIndex = 0
                    vm.openChapterForReading(at: vm.activeReaderIndex + 1)
                }
            }
        case .prevPage:
            if currentPageIndex > 0 {
                isPagingForward = false
                performPageChange { currentPageIndex -= 1 }
            } else if vm.activeReaderIndex > 0 {
                speech.stop()
                isPagingForward = false
                goToLastPageOnLoad = true
                performPageChange {
                    vm.openChapterForReading(at: vm.activeReaderIndex - 1)
                }
            }
        case .nextChapter:
            if vm.activeReaderIndex + 1 < vm.book.chapters.count {
                speech.stop()
                isPagingForward = true
                goToLastPageOnLoad = false
                currentPageIndex = 0
                vm.openChapterForReading(at: vm.activeReaderIndex + 1)
            }
        case .prevChapter:
            if vm.activeReaderIndex > 0 {
                speech.stop()
                isPagingForward = false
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

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if showInterfacePanel {
                            showInterfacePanel = false
                        } else {
                            showControls = false
                        }
                    }
                }

            if showInterfacePanel {
                interfacePanel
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
                            isPagingForward = false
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
                            isPagingForward = true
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
                        withAnimation(.easeInOut(duration: 0.18)) { showInterfacePanel.toggle() }
                    } label: { Label("界面", systemImage: "slider.horizontal.3") }
                    Spacer()
                    Button { showReplaceRulesSheet = true } label: {
                        Label("净化", systemImage: "wand.and.stars")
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

    // MARK: - 界面设置面板（集中所有外观、间距、翻页动画、背景色与点击区域设置）
    private var interfacePanel: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                // 文字颜色和背景（长按自定义）
                VStack(alignment: .leading, spacing: 6) {
                    Text("文字颜色和背景（长按自定义）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(ReaderTheme.allCases) { theme in
                                let pair = vm.readerSettings.colors(for: theme)
                                let selected = vm.readerSettings.theme == theme
                                VStack(spacing: 4) {
                                    Text("Aa")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(Color(hexString: pair.textHex))
                                        .frame(width: 56, height: 34)
                                        .background(Color(hexString: pair.bgHex), in: RoundedRectangle(cornerRadius: 8))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(selected ? Color.blue : Color.gray.opacity(0.35), lineWidth: selected ? 2 : 1)
                                        )
                                    Text(theme.rawValue)
                                        .font(.caption2.weight(selected ? .bold : .regular))
                                        .foregroundColor(selected ? .blue : .primary)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    vm.readerSettings.theme = theme
                                }
                                .onLongPressGesture(minimumDuration: 0.45) {
                                    editingTheme = theme
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // 字号 / 字距 / 行距 / 段距 / 边距
                VStack(spacing: 8) {
                    sliderRow(label: "字号", valueText: "\(Int(vm.readerSettings.fontSize))", value: $vm.readerSettings.fontSize, range: 14...32, step: 1)
                    sliderRow(label: "字距", valueText: String(format: "%.1f", vm.readerSettings.letterSpacing), value: $vm.readerSettings.letterSpacing, range: -1...8, step: 0.5)
                    sliderRow(label: "行距", valueText: "\(Int(vm.readerSettings.lineSpacing))", value: $vm.readerSettings.lineSpacing, range: 0...24, step: 1)
                    sliderRow(label: "段距", valueText: "\(Int(vm.readerSettings.paragraphSpacing))", value: $vm.readerSettings.paragraphSpacing, range: 0...28, step: 1)
                    sliderRow(label: "边距", valueText: "\(Int(vm.readerSettings.horizontalPadding))", value: $vm.readerSettings.horizontalPadding, range: 12...44, step: 2)
                }

                // 翻页动画（覆盖 / 滑动 / 仿真 / 滚动 / 无动画）
                VStack(alignment: .leading, spacing: 6) {
                    Text("翻页动画")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack(spacing: 8) {
                        ForEach(PageTurnAnimation.allCases) { anim in
                            let selected = vm.readerSettings.pageAnimation == anim
                            Button(anim.rawValue) {
                                vm.readerSettings.pageAnimation = anim
                                vm.readerSettings.pageMode = (anim == .scroll) ? .scroll : .tapPage
                            }
                            .font(.caption.weight(selected ? .bold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(selected ? Color.blue : Color.gray.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                            .foregroundColor(selected ? .white : .primary)
                        }
                    }
                }

                // 简繁 / 缩进 / 加粗 / 常亮 / OCR / 点击区域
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

                HStack(spacing: 12) {
                    Button {
                        showClickZoneSheet = true
                    } label: {
                        Label("点击区域设置", systemImage: "square.grid.3x3")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Toggle("图片OCR", isOn: $vm.readerSettings.enableImageOCR)
                        .font(.caption)
                        .fixedSize()
                }
            }
            .padding(14)
        }
        .frame(maxHeight: 390)
        .background(.ultraThinMaterial)
    }

    private func sliderRow(
        label: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        HStack {
            Text("\(label) \(valueText)")
                .font(.caption)
                .monospacedDigit()
                .frame(width: 68, alignment: .leading)
            Slider(value: value, in: range, step: step)
        }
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

// MARK: - 主题颜色自定义 Sheet（长按任一预设弹出）
private struct ThemeColorEditorSheet: View {
    let theme: ReaderTheme
    let currentPair: ThemeColorPair
    let onSave: (ThemeColorPair) -> Void
    let onReset: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var textColor: Color = .primary
    @State private var bgColor: Color = .white

    var body: some View {
        NavigationStack {
            Form {
                Section("实时预览") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("第 1 章 预览")
                            .font(.headline)
                            .foregroundColor(textColor)
                        Text("　　长按任意主题色块即可自由修改文字颜色与背景颜色，保存后自动应用到阅读界面。")
                            .font(.subheadline)
                            .foregroundColor(textColor)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(bgColor, in: RoundedRectangle(cornerRadius: 10))
                }

                Section("颜色设置") {
                    ColorPicker("文字颜色", selection: $textColor, supportsOpacity: false)
                    ColorPicker("背景颜色", selection: $bgColor, supportsOpacity: false)
                }

                Section {
                    Button("恢复「\(theme.rawValue)」默认配色") {
                        let def = theme.defaultColors
                        textColor = Color(hexString: def.textHex)
                        bgColor = Color(hexString: def.bgHex)
                        onReset()
                    }
                    .foregroundColor(.orange)
                }
            }
            .navigationTitle("自定义：\(theme.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(ThemeColorPair(textHex: textColor.toHexString(), bgHex: bgColor.toHexString()))
                        dismiss()
                    }
                }
            }
            .onAppear {
                textColor = Color(hexString: currentPair.textHex)
                bgColor = Color(hexString: currentPair.bgHex)
            }
        }
    }
}

// MARK: - 九宫格点击区域设置
private struct ClickZoneSettingsSheet: View {
    @Binding var config: ClickZoneConfig
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("点击屏幕各区域可触发对应操作（非「滚动」模式下生效）")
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

// MARK: - 净化替换规则管理 Sheet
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
