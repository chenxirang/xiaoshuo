import Foundation
import WebKit
import SwiftUI

// MARK: - 定位结果
public struct PickedElementInfo: Equatable {
    public let selector: String
    public let tag: String
    public let text: String
    public let href: String
    public let matchCount: Int
}

// MARK: - WebView 控制器（供主界面与后台批量抓取共用）
@MainActor
public final class NovelParserViewModel: NSObject, ObservableObject {
    @Published public var urlInput: String = "https://"
    @Published public var currentURLString: String = ""
    @Published public var pageTitle: String = ""
    @Published public var isLoading: Bool = false
    @Published public var canGoBack: Bool = false

    @Published public var step: ParseStep = .detail
    @Published public var isPickMode: Bool = false
    @Published public var activeField: PickField = .intro

    @Published public var rule: NovelSiteRule = NovelSiteRule(domain: "")
    @Published public var book: NovelBook = NovelBook(sourceURL: "", domain: "")

    @Published public var statusMessage: String = "输入小说网站网址并打开，然后手动进入小说详情页"
    @Published public var previewText: String = ""

    // 批量抓取状态
    @Published public var isBatchFetching: Bool = false
    @Published public var batchProgress: Double = 0
    @Published public var batchDelaySeconds: Double = 0.8
    private var stopBatchFlag: Bool = false

    public weak var webView: WKWebView?
    private var batchFetcher: HiddenChapterFetcher?

    public func loadURL() {
        var trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed) else {
            statusMessage = "网址格式不正确"
            return
        }
        urlInput = url.absoluteString
        webView?.load(URLRequest(url: url))
    }

    public func goBack() {
        webView?.goBack()
    }

    public func reload() {
        webView?.reload()
    }

    public func switchStep(_ newStep: ParseStep) {
        step = newStep
        let fields = PickField.fields(for: newStep)
        if let first = fields.first {
            activeField = first
        }
        if newStep == .result {
            setPickMode(false)
        } else {
            syncPickModeToWeb()
        }
    }

    public func setPickMode(_ enabled: Bool) {
        isPickMode = enabled
        syncPickModeToWeb()
        statusMessage = enabled ? "定位已开启：请在网页中点击「\(activeField.rawValue)」" : "定位已关闭，可正常浏览翻页"
    }

    public func selectField(_ field: PickField) {
        activeField = field
        if isPickMode {
            syncPickModeToWeb()
            statusMessage = "请在网页中点击「\(field.rawValue)」"
        } else {
            let sel = rule.selector(for: field)
            if !sel.isEmpty {
                highlightSelector(sel)
            }
        }
    }

    public func syncPickModeToWeb() {
        let mode: String
        switch activeField {
        case .chapterList: mode = "list"
        case .contentBody: mode = "content"
        default: mode = "single"
        }
        let js = "window.__gnoixNP && window.__gnoixNP.setPickMode(\(isPickMode ? "true" : "false"), '\(mode)');"
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    public func highlightSelector(_ selector: String) {
        let escaped = Self.jsString(selector)
        webView?.evaluateJavaScript("window.__gnoixNP && window.__gnoixNP.highlight(\(escaped));", completionHandler: nil)
    }

    fileprivate func handlePageNavigated(url: URL?) {
        guard let url else { return }
        currentURLString = url.absoluteString
        urlInput = url.absoluteString
        let host = url.host?.lowercased() ?? ""
        if host != rule.domain {
            if let saved = NovelStorage.shared.rule(for: url) {
                rule = saved
                statusMessage = "已自动加载 \(host) 保存的解析规则"
            } else {
                rule = NovelSiteRule(domain: host)
            }
            if book.domain.isEmpty {
                book.domain = host
                book.sourceURL = url.absoluteString
            }
        }
    }

    fileprivate func handlePicked(_ info: PickedElementInfo) {
        rule.setSelector(info.selector, for: activeField)
        if !rule.domain.isEmpty {
            NovelStorage.shared.saveRule(rule)
        }
        statusMessage = "已定位「\(activeField.rawValue)」(\(info.selector))，匹配 \(info.matchCount) 项"
        if !info.text.isEmpty {
            previewText = info.text
        }
        // 自动关闭定位模式，方便用户核对或进入下一步
        isPickMode = false
        syncPickModeToWeb()
    }

    // MARK: - 自动抓取：1. 详情页简介
    public func scrapeDetail() {
        let t = Self.jsString(rule.titleSelector)
        let a = Self.jsString(rule.authorSelector)
        let i = Self.jsString(rule.introSelector)
        let js = "window.__gnoixNP ? window.__gnoixNP.extractDetail(\(t), \(a), \(i)) : '{}';"
        webView?.evaluateJavaScript(js) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.statusMessage = "抓取简介失败：\(error.localizedDescription)"
                    return
                }
                guard let json = result as? String,
                      let data = json.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
                    self.statusMessage = "未提取到详情数据"
                    return
                }
                self.book.sourceURL = self.currentURLString
                self.book.domain = self.rule.domain
                self.book.title = dict["title"] ?? ""
                self.book.author = dict["author"] ?? ""
                self.book.intro = dict["intro"] ?? ""
                self.book.updatedAt = Date()
                self.previewText = "书名：\(self.book.title)\n作者：\(self.book.author)\n简介：\(self.book.intro)"
                self.statusMessage = "已抓取小说简介（可继续前往目录页）"
            }
        }
    }

    // MARK: - 自动抓取：2. 目录页章节标题与链接
    public func scrapeCatalog() {
        let sel = rule.chapterLinkSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sel.isEmpty else {
            statusMessage = "请先开启「定位」点击目录页任意一章"
            return
        }
        let js = "window.__gnoixNP ? window.__gnoixNP.extractCatalog(\(Self.jsString(sel))) : '[]';"
        webView?.evaluateJavaScript(js) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.statusMessage = "抓取目录失败：\(error.localizedDescription)"
                    return
                }
                guard let json = result as? String,
                      let data = json.data(using: .utf8),
                      let items = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
                    self.statusMessage = "目录解析为空，请重新定位"
                    return
                }
                self.book.chapters = items.enumerated().map { idx, item in
                    NovelChapter(
                        index: idx + 1,
                        title: item["title"] ?? "第\(idx + 1)章",
                        url: item["url"] ?? ""
                    )
                }
                self.book.updatedAt = Date()
                let sample = self.book.chapters.prefix(8).map { "\($0.index). \($0.title)" }.joined(separator: "\n")
                self.previewText = "共抓取 \(self.book.chapters.count) 章\n" + sample
                self.statusMessage = "已抓取 \(self.book.chapters.count) 个章节标题，可前往正文页定位"
            }
        }
    }

    // MARK: - 自动抓取：3. 当前正文页预览
    public func scrapeCurrentContent() {
        let c = rule.contentSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else {
            statusMessage = "请先开启「定位」点击正文内容区域"
            return
        }
        let r = Self.jsString(rule.removeSelectors)
        let n = Self.jsString(rule.nextPageSelector)
        let js = "window.__gnoixNP ? window.__gnoixNP.extractContent(\(Self.jsString(c)), \(r), \(n)) : '{}';"
        webView?.evaluateJavaScript(js) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.statusMessage = "抓取正文失败：\(error.localizedDescription)"
                    return
                }
                guard let json = result as? String,
                      let data = json.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
                    self.statusMessage = "正文提取为空"
                    return
                }
                let content = dict["content"] ?? ""
                self.previewText = String(content.prefix(800))
                if let idx = self.book.chapters.firstIndex(where: { $0.url == self.currentURLString }) {
                    self.book.chapters[idx].content = content
                }
                self.statusMessage = "正文抓取成功，共 \(content.count) 字"
            }
        }
    }

    // MARK: - 自动批量抓取全部章节正文
    public func startBatchFetch() {
        guard !book.chapters.isEmpty else {
            statusMessage = "请先在「目录页」抓取章节列表"
            return
        }
        let contentSel = rule.contentSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contentSel.isEmpty else {
            statusMessage = "请先在「正文页」定位正文选择器"
            return
        }
        if isBatchFetching { return }

        stopBatchFlag = false
        isBatchFetching = true
        let fetcher = HiddenChapterFetcher()
        batchFetcher = fetcher

        Task { @MainActor in
            let total = book.chapters.count
            for idx in 0..<total {
                if stopBatchFlag { break }
                if book.chapters[idx].isFetched {
                    batchProgress = Double(idx + 1) / Double(total)
                    continue
                }
                let chURL = book.chapters[idx].url
                statusMessage = "正在抓取 [\(idx + 1)/\(total)]：\(book.chapters[idx].title)"
                do {
                    let text = try await fetcher.fetchChapter(
                        urlString: chURL,
                        contentSelector: contentSel,
                        removeSelectors: rule.removeSelectors,
                        nextPageSelector: rule.nextPageSelector
                    )
                    book.chapters[idx].content = text
                    book.chapters[idx].error = nil
                } catch {
                    book.chapters[idx].error = error.localizedDescription
                }
                batchProgress = Double(idx + 1) / Double(total)
                let delayNs = UInt64(max(0.2, batchDelaySeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: delayNs)
            }
            isBatchFetching = false
            batchFetcher = nil
            statusMessage = stopBatchFlag
                ? "已暂停：已完成 \(book.fetchedCount)/\(total) 章"
                : "批量抓取完成：成功 \(book.fetchedCount)/\(total) 章"
        }
    }

    public func stopBatchFetch() {
        stopBatchFlag = true
    }

    // MARK: - 导出 TXT / JSON 临时文件
    public func exportTXTURL() -> URL? {
        let name = (book.title.isEmpty ? "novel" : book.title).replacingOccurrences(of: "/", with: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).txt")
        do {
            try book.renderTXT().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            statusMessage = "导出 TXT 失败：\(error.localizedDescription)"
            return nil
        }
    }

    public func exportJSONURL() -> URL? {
        let name = (book.title.isEmpty ? "novel" : book.title).replacingOccurrences(of: "/", with: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).json")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(book)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            statusMessage = "导出 JSON 失败：\(error.localizedDescription)"
            return nil
        }
    }

    static func jsString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]),
              let arr = String(data: data, encoding: .utf8),
              arr.count >= 2 else { return "\"\"" }
        return String(arr.dropFirst().dropLast())
    }
}

// MARK: - 后台隐藏 WebView 抓取单章正文（兼容 JS 渲染站点）
@MainActor
private final class HiddenChapterFetcher: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var continuation: CheckedContinuation<Void, Error>?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let userContent = WKUserContentController()
        let script = WKUserScript(source: DOMInspectorJS.bootstrapScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        userContent.addUserScript(script)
        config.userContentController = userContent
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
    }

    func fetchChapter(
        urlString: String,
        contentSelector: String,
        removeSelectors: String,
        nextPageSelector: String
    ) async throws -> String {
        var collected: [String] = []
        var visited = Set<String>()
        var current = urlString
        var pageLimit = 8

        while !current.isEmpty, pageLimit > 0, !visited.contains(current) {
            visited.insert(current)
            pageLimit -= 1
            guard let url = URL(string: current) else { break }
            try await load(url: url)
            try? await Task.sleep(nanoseconds: 350_000_000)

            let js = "window.__gnoixNP ? window.__gnoixNP.extractContent(\(NovelParserViewModel.jsString(contentSelector)), \(NovelParserViewModel.jsString(removeSelectors)), \(NovelParserViewModel.jsString(nextPageSelector))) : '{}';"
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            guard let data = raw.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
                break
            }
            let text = dict["content"] ?? ""
            if !text.isEmpty { collected.append(text) }

            let nextURL = dict["nextURL"] ?? ""
            // 防止「下一页」直接跳到下一章（仅当同一章节分页 URL 相似时跟进）
            if !nextURL.isEmpty && nextURL.contains("_") && nextURL != current {
                current = nextURL
            } else {
                break
            }
        }
        return collected.joined(separator: "\n\n")
    }

    private func load(url: URL) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            self.webView.load(URLRequest(url: url, timeoutInterval: 20))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

// MARK: - SwiftUI WKWebView 桥接
public struct ParserWebView: UIViewRepresentable {
    @ObservedObject var viewModel: NovelParserViewModel

    public func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    public func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true

        let controller = WKUserContentController()
        let script = WKUserScript(source: DOMInspectorJS.bootstrapScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        controller.addUserScript(script)
        controller.add(context.coordinator, name: "gnoixNP")
        config.userContentController = controller

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        viewModel.webView = wv
        return wv
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {}

    public final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let viewModel: NovelParserViewModel

        init(viewModel: NovelParserViewModel) {
            self.viewModel = viewModel
        }

        public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "gnoixNP",
                  let body = message.body as? [String: Any],
                  (body["type"] as? String) == "picked" else { return }

            let info = PickedElementInfo(
                selector: body["selector"] as? String ?? "",
                tag: body["tag"] as? String ?? "",
                text: body["text"] as? String ?? "",
                href: body["href"] as? String ?? "",
                matchCount: body["matchCount"] as? Int ?? 0
            )
            Task { @MainActor in
                viewModel.handlePicked(info)
            }
        }

        public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                viewModel.isLoading = true
                viewModel.canGoBack = webView.canGoBack
            }
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                viewModel.isLoading = false
                viewModel.canGoBack = webView.canGoBack
                viewModel.pageTitle = webView.title ?? ""
                viewModel.handlePageNavigated(url: webView.url)
                viewModel.syncPickModeToWeb()
            }
        }

        public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                viewModel.isLoading = false
                viewModel.statusMessage = "加载失败：\(error.localizedDescription)"
            }
        }
    }
}
