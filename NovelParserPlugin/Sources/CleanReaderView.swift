import SwiftUI
import AVFoundation
import UIKit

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

// MARK: - 纯净阅读器（移植 Legado 核心正文功能 + 左侧目录/书签抽屉 + 听书 + 净化 + OCR 开关）
public struct CleanReaderView: View {
    @ObservedObject var vm: NovelParserViewModel
    let onClose: () -> Void

    @StateObject private var speech = NovelSpeechReader()
    @State private var showControls = true
    @State private var showCatalogDrawer = false
    @State private var drawerTab = 0 // 0=目录, 1=书签
    @State private var reverseCatalog = false
    @State private var showTypographyPanel = false
    @State private var showReplaceRulesSheet = false
    @State private var showSearchSheet = false
    @State private var searchQuery = ""
    @State private var sleepMinutesRemaining: Int = 0
    @State private var sleepTimerTask: Task<Void, Never>?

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
        ZStack(alignment: .leading) {
            bgColor.ignoresSafeArea()

            // 正文滚动区
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: vm.readerSettings.paragraphSpacing) {
                        Text(currentTitle)
                            .font(.title3.weight(.bold))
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
                            let paragraphs = vm.readerSettings.paragraphs(from: vm.activeReaderText, rules: vm.replaceRules)
                            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, p in
                                Text(p)
                                    .font(.system(size: vm.readerSettings.fontSize))
                                    .lineSpacing(vm.readerSettings.lineSpacing)
                                    .foregroundColor(fgColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        // 章末快捷翻页
                        HStack(spacing: 12) {
                            Button("上一章") {
                                speech.stop()
                                vm.openChapterForReading(at: vm.activeReaderIndex - 1)
                                proxy.scrollTo("top", anchor: .top)
                            }
                            .buttonStyle(.bordered)
                            .disabled(vm.activeReaderIndex <= 0)

                            Spacer()

                            Button("下一章") {
                                speech.stop()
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
                    .padding(.vertical, 64)
                }
                .overlay {
                    if vm.readerSettings.pageMode == .tapPage && !showControls && !showCatalogDrawer {
                        GeometryReader { geo in
                            HStack(spacing: 0) {
                                Color.clear.contentShape(Rectangle())
                                    .frame(width: geo.size.width * 0.32)
                                    .onTapGesture {
                                        if vm.activeReaderIndex > 0 {
                                            speech.stop()
                                            vm.openChapterForReading(at: vm.activeReaderIndex - 1)
                                        }
                                    }
                                Color.clear.contentShape(Rectangle())
                                    .frame(width: geo.size.width * 0.36)
                                    .onTapGesture {
                                        withAnimation(.easeInOut(duration: 0.2)) { showControls = true }
                                    }
                                Color.clear.contentShape(Rectangle())
                                    .frame(width: geo.size.width * 0.32)
                                    .onTapGesture {
                                        if vm.activeReaderIndex + 1 < vm.book.chapters.count {
                                            speech.stop()
                                            vm.openChapterForReading(at: vm.activeReaderIndex + 1)
                                        }
                                    }
                            }
                        }
                    }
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

            // 顶部 & 底部控制栏（对标参考图 7 + Legado 完整工具）
            if showControls && !showCatalogDrawer {
                VStack(spacing: 0) {
                    // 顶栏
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

                        // 听书 TTS
                        Button {
                            if speech.isSpeaking {
                                speech.togglePause()
                            } else {
                                let text = vm.readerSettings.formatText(vm.activeReaderText, rules: vm.replaceRules)
                                speech.speak(text: currentTitle + "\n" + text, rate: vm.readerSettings.speechRate)
                            }
                        } label: {
                            Image(systemName: speech.isSpeaking ? (speech.isPaused ? "play.circle.fill" : "pause.circle.fill") : "headphones")
                                .font(.system(size: 18))
                        }

                        // 书内搜索
                        Button {
                            showSearchSheet = true
                        } label: {
                            Image(systemName: "magnifyingglass").font(.system(size: 16))
                        }

                        // 书签
                        Button {
                            vm.toggleBookmark(at: vm.activeReaderIndex)
                        } label: {
                            Image(systemName: vm.isBookmarked(at: vm.activeReaderIndex) ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 17))
                                .foregroundColor(vm.isBookmarked(at: vm.activeReaderIndex) ? .orange : .primary)
                        }

                        // 重新抓取本章
                        Button {
                            vm.forceRefetchCurrentChapter()
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 16))
                        }

                        // 关闭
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

                    Spacer()

                    // 排版设置浮层
                    if showTypographyPanel {
                        typographyPanel
                    }

                    // 听书运行中控制条
                    if speech.isSpeaking {
                        HStack(spacing: 12) {
                            Image(systemName: "waveform").foregroundColor(.blue)
                            Text("语速")
                                .font(.caption)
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

                    // 底部主工具栏（进度滑块 + 目录/排版/净化）
                    VStack(spacing: 10) {
                        if vm.book.chapters.count > 1 {
                            HStack(spacing: 10) {
                                Button("上一章") {
                                    speech.stop()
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
                                        vm.openChapterForReading(at: vm.activeReaderIndex)
                                    }
                                }

                                Button("下一章") {
                                    speech.stop()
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
                            } label: {
                                Label("目录", systemImage: "list.bullet")
                            }
                            Spacer()
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { showTypographyPanel.toggle() }
                            } label: {
                                Label("排版", systemImage: "slider.horizontal.3")
                            }
                            Spacer()
                            Button {
                                showReplaceRulesSheet = true
                            } label: {
                                Label("净化", systemImage: "wand.and.stars")
                            }
                            Spacer()
                            Text("第 \(vm.activeReaderIndex + 1)/\(vm.book.chapters.count) 章")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial)
                }
            }

            // 左侧滑出抽屉（目录 / 书签 + 正倒序）
            if showCatalogDrawer {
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
                            Button(reverseCatalog ? "倒序" : "正序") {
                                reverseCatalog.toggle()
                            }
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
                            Text("暂无书签，点击阅读器右上角书签图标即可添加")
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
        .sheet(isPresented: $showReplaceRulesSheet) {
            ReplaceRulesSheet(rules: $vm.replaceRules)
        }
        .sheet(isPresented: $showSearchSheet) {
            inBookSearchSheet
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = vm.readerSettings.keepScreenAwake
            speech.onFinishedChapter = {
                if vm.activeReaderIndex + 1 < vm.book.chapters.count {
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
            if !Task.isCancelled {
                speech.stop()
            }
        }
    }

    private var inBookSearchSheet: some View {
        let hits = vm.searchCachedChapters(query: searchQuery)
        return NavigationStack {
            List {
                if searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("输入关键词搜索已缓存章节内容")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else if hits.isEmpty {
                    Text("未找到匹配内容")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(hits) { hit in
                        Button {
                            speech.stop()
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

    // MARK: - 排版与功能设置面板（对标 Legado 界面设置）
    private var typographyPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 主题配色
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

            // 字号 / 行距 / 段距 / 边距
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

            // 简繁 / 缩进 / 常亮 / OCR 开关
            HStack(spacing: 12) {
                Picker("", selection: $vm.readerSettings.scriptMode) {
                    ForEach(ChineseScriptMode.allCases) { m in Text(m.rawValue).tag(m) }
                }
                .pickerStyle(.segmented)
                .frame(width: 120)

                Toggle("缩进", isOn: $vm.readerSettings.firstLineIndent).font(.caption).fixedSize()
                Toggle("常亮", isOn: $vm.readerSettings.keepScreenAwake).font(.caption).fixedSize()
                Toggle("图片OCR", isOn: $vm.readerSettings.enableImageOCR).font(.caption).fixedSize()
            }
            HStack(spacing: 10) {
                Text("翻页").font(.caption)
                Picker("", selection: $vm.readerSettings.pageMode) {
                    ForEach(ReaderPageMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 170)
                Spacer()
                Text("返回点右上角 ✕").font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial)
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
