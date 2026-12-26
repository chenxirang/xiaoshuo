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

// MARK: - WebView 控制器（主界面 + 极速 HTTP 并发抓取 + WebView 兜底）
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
    @Published public var batchDelaySeconds: Double = 0.15
    @Published public var maxConcurrency: Int = 4
    @Published public var batchStartChapter: Int = 1
    @Published public var batchEndChapter: Int = 20
    @Published public var preloadAheadCount: Int = 5
    @Published public var readingChapterIndex: Int? = nil
    @Published public var isFetchingSingleChapter: Bool = false
    private var stopBatchFlag: Bool = false
    private var preloadTask: Task<Void, Never>?

    public weak var webView: WKWebView?
    private var cachedUserAgent: String = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    private var fastScraper: FastChapterScraper?
    private var fallbackFetcher: HiddenChapterFetcher?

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
            if newStep == .content,
               let firstChapter = book.chapters.first,
               !book.chapters.contains(where: { $0.url == currentURLString }),
               let url = URL(string: firstChapter.url) {
                urlInput = firstChapter.url
                webView?.load(URLRequest(url: url))
                statusMessage = "已自动打开第 1 章：\(firstChapter.title)，点击「点击定位」选取正文"
            }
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

    fileprivate func refreshUserAgent() {
        webView?.evaluateJavaScript("navigator.userAgent") { [weak self] val, _ in
            if let ua = val as? String, !ua.isEmpty {
                Task { @MainActor in
                    self?.cachedUserAgent = ua
                }
            }
        }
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

    // MARK: - 自动抓取：2. 目录页章节标题与链接（支持自动翻页抓取多页目录）
    public func scrapeCatalog() {
        let sel = rule.chapterLinkSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sel.isEmpty else {
            statusMessage = "请先开启「定位」点击目录页任意一章"
            return
        }
        let nextSel = rule.catalogNextPageSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        let js = "window.__gnoixNP ? window.__gnoixNP.extractCatalog(\(Self.jsString(sel)), \(Self.jsString(nextSel))) : '{}';"
        webView?.evaluateJavaScript(js) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.statusMessage = "抓取目录失败：\(error.localizedDescription)"
                    return
                }
                guard let json = result as? String,
                      let data = json.data(using: .utf8),
                      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let firstItems = payload["items"] as? [[String: String]] else {
                    self.statusMessage = "目录解析为空，请重新定位"
                    return
                }

                var collected: [(title: String, url: String)] = []
                var seenURLs = Set<String>()
                for item in firstItems {
                    let u = item["url"] ?? ""
                    let t = item["title"] ?? ""
                    if !u.isEmpty && !t.isEmpty && !seenURLs.contains(u) {
                        seenURLs.insert(u)
                        collected.append((title: t, url: u))
                    }
                }

                // 若定位了「目录下一页」，自动通过 HTTP + DOMParser 连续翻页抓取
                var nextURL = payload["nextURL"] as? String ?? ""
                var pageNum = 1
                if !nextSel.isEmpty && !nextURL.isEmpty {
                    let scraper = FastChapterScraper(userAgent: self.cachedUserAgent, referer: self.currentURLString)
                    let cookies = await scraper.loadWebViewCookies()
                    var visitedPages = Set<String>([self.currentURLString])
                    let maxPages = 50

                    while !nextURL.isEmpty, pageNum < maxPages, !visitedPages.contains(nextURL) {
                        visitedPages.insert(nextURL)
                        pageNum += 1
                        self.statusMessage = "正在自动翻页抓取目录第 \(pageNum) 页（已获取 \(collected.count) 章）…"
                        guard let html = try? await FastHTTPClient.fetchHTML(
                            urlString: nextURL,
                            userAgent: scraper.userAgent,
                            referer: self.currentURLString,
                            cookies: cookies
                        ),
                              let parsed = try? await scraper.parseCatalogHTML(
                                html: html,
                                baseURL: nextURL,
                                listSelector: sel,
                                nextPageSelector: nextSel
                              ) else {
                            break
                        }
                        var addedCount = 0
                        for item in parsed.items {
                            if !item.url.isEmpty && !item.title.isEmpty && !seenURLs.contains(item.url) {
                                seenURLs.insert(item.url)
                                collected.append((title: item.title, url: item.url))
                                addedCount += 1
                            }
                        }
                        if addedCount == 0 { break }
                        nextURL = parsed.nextURL
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                }

                self.book.chapters = collected.enumerated().map { idx, item in
                    NovelChapter(index: idx + 1, title: item.title, url: item.url)
                }
                self.book.updatedAt = Date()
                if !self.book.chapters.isEmpty {
                    self.batchStartChapter = 1
                    self.batchEndChapter = min(self.book.chapters.count, max(20, self.batchEndChapter))
                }
                let sample = self.book.chapters.prefix(8).map { "\($0.index). \($0.title)" }.joined(separator: "\n")
                self.previewText = "共抓取 \(pageNum) 页 / \(self.book.chapters.count) 章\n" + sample
                self.statusMessage = "已抓取 \(pageNum) 页共 \(self.book.chapters.count) 章，可点「下一步：正文页」"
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

    // MARK: - 极速批量抓取（类似 Python requests + BeautifulSoup：URLSession 并发 + DOMParser）
    public func startBatchFetch(rangeOnly: Bool = false) {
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

        let scraper = FastChapterScraper(userAgent: cachedUserAgent, referer: currentURLString)
        self.fastScraper = scraper
        let removeSel = rule.removeSelectors
        let nextSel = rule.nextPageSelector
        let concurrency = max(1, min(6, maxConcurrency))
        let delayNs = UInt64(max(0.05, batchDelaySeconds) * 1_000_000_000)

        let total = book.chapters.count
        let lower: Int
        let upper: Int
        if rangeOnly {
            lower = max(0, min(total - 1, batchStartChapter - 1))
            upper = max(lower, min(total - 1, batchEndChapter - 1))
        } else {
            lower = 0
            upper = total - 1
        }
        let targetIndices = Array(lower...upper)
        let pendingIndices = targetIndices.filter { !book.chapters[$0].isFetched }

        Task { @MainActor in
            var completed = targetIndices.count - pendingIndices.count
            let targetTotal = targetIndices.count
            var fallbackCount = 0
            batchProgress = targetTotal > 0 ? Double(completed) / Double(targetTotal) : 1

            // 先把 WKWebView 的 Cookie 同步到 URLSession 请求头里（兼容登录态/反爬 Cookie）
            let allCookies = await scraper.loadWebViewCookies()

            let chapterURLs = book.chapters.map(\.url)
            var nextCursor = 0
            await withTaskGroup(of: (Int, Result<String, Error>, Bool).self) { group in
                @MainActor
                func enqueueNext() {
                    guard !stopBatchFlag, nextCursor < pendingIndices.count else { return }
                    let idx = pendingIndices[nextCursor]
                    nextCursor += 1
                    let urlString = chapterURLs[idx]
                    group.addTask {
                        do {
                            // 1) 极速 HTTP 拉取 HTML（不加载图片/CSS/JS）
                            let html = try await FastHTTPClient.fetchHTML(
                                urlString: urlString,
                                userAgent: scraper.userAgent,
                                referer: scraper.referer,
                                cookies: allCookies
                            )
                            // 2) 用单实例空白 WKWebView 的 DOMParser 提取全部匹配段落（约 2ms）
                            let parsed = try await scraper.parseHTML(
                                html: html,
                                baseURL: urlString,
                                contentSelector: contentSel,
                                removeSelectors: removeSel,
                                nextPageSelector: nextSel
                            )
                            var finalText = parsed.content

                            // 可选：跟进同一章节分页（如 _2.html）
                            if !finalText.isEmpty, !parsed.nextURL.isEmpty,
                               parsed.nextURL.contains("_"), parsed.nextURL != urlString {
                                var curNext = parsed.nextURL
                                var visited = Set<String>([urlString])
                                var pageLimit = 6
                                while !curNext.isEmpty, pageLimit > 0, !visited.contains(curNext) {
                                    visited.insert(curNext)
                                    pageLimit -= 1
                                    if let nextHTML = try? await FastHTTPClient.fetchHTML(
                                        urlString: curNext,
                                        userAgent: scraper.userAgent,
                                        referer: urlString,
                                        cookies: allCookies
                                    ),
                                       let nextParsed = try? await scraper.parseHTML(
                                        html: nextHTML,
                                        baseURL: curNext,
                                        contentSelector: contentSel,
                                        removeSelectors: removeSel,
                                        nextPageSelector: nextSel
                                    ) {
                                        if !nextParsed.content.isEmpty {
                                            finalText += "\n\n" + nextParsed.content
                                        }
                                        curNext = (nextParsed.nextURL.contains("_") && nextParsed.nextURL != curNext) ? nextParsed.nextURL : ""
                                    } else {
                                        break
                                    }
                                }
                            }

                            if delayNs > 0 { try? await Task.sleep(nanoseconds: delayNs) }
                            return (idx, .success(finalText), false)
                        } catch {
                            return (idx, .failure(error), false)
                        }
                    }
                }

                // 启动并发窗口
                for _ in 0..<min(concurrency, pendingIndices.count) {
                    enqueueNext()
                }

                for await (idx, result, _) in group {
                    var needsFallback = false
                    switch result {
                    case .success(let text):
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            needsFallback = true
                        } else {
                            book.chapters[idx].content = text
                            book.chapters[idx].error = nil
                        }
                    case .failure(let error):
                        book.chapters[idx].error = error.localizedDescription
                        needsFallback = true
                    }

                    // 3) 单章为空或被拦截时，自动回退完整 WebView 抓取这一章
                    if needsFallback && !stopBatchFlag {
                        fallbackCount += 1
                        if self.fallbackFetcher == nil {
                            self.fallbackFetcher = HiddenChapterFetcher()
                        }
                        if let fbText = try? await self.fallbackFetcher?.fetchChapter(
                            urlString: book.chapters[idx].url,
                            contentSelector: contentSel,
                            removeSelectors: removeSel,
                            nextPageSelector: nextSel
                        ), !fbText.isEmpty {
                            book.chapters[idx].content = fbText
                            book.chapters[idx].error = nil
                        }
                    }

                    completed += 1
                    batchProgress = targetTotal > 0 ? Double(completed) / Double(targetTotal) : 1
                    let modeTag = fallbackCount > 0 ? "极速+\(fallbackCount)兜底" : "极速HTTP×\(concurrency)"
                    statusMessage = "[\(modeTag)] \(completed)/\(targetTotal)：\(book.chapters[idx].title)"

                    if !stopBatchFlag {
                        enqueueNext()
                    }
                }
            }

            isBatchFetching = false
            fastScraper = nil
            fallbackFetcher = nil
            statusMessage = stopBatchFlag
                ? "已暂停：已完成 \(book.fetchedCount)/\(total) 章"
                : "抓取完成：成功 \(book.fetchedCount)/\(total) 章"
        }
    }

    public func stopBatchFetch() {
        stopBatchFlag = true
        preloadTask?.cancel()
        preloadTask = nil
    }

    // MARK: - 边读边预加载：打开某章时即时抓取（如未缓存）并后台预加载后续 N 章
    public func openChapterForReading(at index: Int) {
        guard book.chapters.indices.contains(index) else { return }
        readingChapterIndex = index
        let contentSel = rule.contentSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contentSel.isEmpty else {
            statusMessage = "请先在「正文页」定位正文选择器后再阅读抓取"
            return
        }

        if !book.chapters[index].isFetched {
            isFetchingSingleChapter = true
            Task { @MainActor in
                await fetchSingleChapter(at: index, contentSelector: contentSel)
                isFetchingSingleChapter = false
                triggerPreloadAhead(from: index + 1, contentSelector: contentSel)
            }
        } else {
            triggerPreloadAhead(from: index + 1, contentSelector: contentSel)
        }
    }

    private func triggerPreloadAhead(from startIndex: Int, contentSelector: String) {
        preloadTask?.cancel()
        let count = max(1, min(30, preloadAheadCount))
        let endIndex = min(book.chapters.count - 1, startIndex + count - 1)
        guard startIndex <= endIndex else { return }

        preloadTask = Task { @MainActor in
            for idx in startIndex...endIndex {
                if Task.isCancelled || isBatchFetching { break }
                if book.chapters[idx].isFetched { continue }
                await fetchSingleChapter(at: idx, contentSelector: contentSelector)
                // 温和间隔防风控
                try? await Task.sleep(nanoseconds: UInt64(max(0.4, batchDelaySeconds) * 1_000_000_000))
            }
        }
    }

    private func fetchSingleChapter(at index: Int, contentSelector: String) async {
        guard book.chapters.indices.contains(index) else { return }
        let urlString = book.chapters[index].url
        let removeSel = rule.removeSelectors
        let nextSel = rule.nextPageSelector

        let scraper = FastChapterScraper(userAgent: cachedUserAgent, referer: currentURLString)
        let cookies = await scraper.loadWebViewCookies()

        do {
            let html = try await FastHTTPClient.fetchHTML(
                urlString: urlString,
                userAgent: scraper.userAgent,
                referer: scraper.referer,
                cookies: cookies
            )
            let parsed = try await scraper.parseHTML(
                html: html,
                baseURL: urlString,
                contentSelector: contentSelector,
                removeSelectors: removeSel,
                nextPageSelector: nextSel
            )
            if !parsed.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                book.chapters[index].content = parsed.content
                book.chapters[index].error = nil
                return
            }
        } catch {}

        // 单章 HTTP 为空或失败时回退 WebView
        if self.fallbackFetcher == nil {
            self.fallbackFetcher = HiddenChapterFetcher()
        }
        if let fbText = try? await self.fallbackFetcher?.fetchChapter(
            urlString: urlString,
            contentSelector: contentSelector,
            removeSelectors: removeSel,
            nextPageSelector: nextSel
        ), !fbText.isEmpty {
            book.chapters[index].content = fbText
            book.chapters[index].error = nil
        } else {
            book.chapters[index].error = "抓取失败，可重试"
        }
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

// MARK: - 纯 HTTP 抓取器（相当于 Python requests，支持 UTF-8 / GB18030 自动识别）
private enum FastHTTPClient {
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static func fetchHTML(
        urlString: String,
        userAgent: String,
        referer: String,
        cookies: [HTTPCookie]
    ) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        if !referer.isEmpty {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        }
        // 附带与域名匹配的 WKWebView Cookie
        if let host = url.host?.lowercased(), !cookies.isEmpty {
            let matched = cookies.filter { cookie in
                let dom = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return host == dom || host.hasSuffix("." + dom)
            }
            if !matched.isEmpty {
                let cookieHeader = HTTPCookie.requestHeaderFields(with: matched)["Cookie"]
                if let cookieHeader {
                    req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
                }
            }
        }

        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return decodeHTML(data: data, response: response)
    }

    private static func decodeHTML(data: Data, response: URLResponse) -> String {
        // 1. 先检查 HTTP 响应头中的 charset
        if let encName = response.textEncodingName?.lowercased() {
            if encName.contains("gb") {
                if let s = decodeGB18030(data) { return s }
            } else if encName.contains("utf-8") || encName.contains("utf8") {
                if let s = String(data: data, encoding: .utf8) { return s }
            }
        }
        // 2. 检查 HTML 前 1024 字节里的 <meta charset=...>
        let headData = data.prefix(1024)
        if let headASCII = String(data: headData, encoding: .ascii)?.lowercased() {
            if headASCII.contains("charset=gb") || headASCII.contains("charset=\"gb") || headASCII.contains("charset='gb") {
                if let s = decodeGB18030(data) { return s }
            }
        }
        // 3. 优先 UTF-8，失败回退 GB18030（兼容绝大多数中文老小说站）
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = decodeGB18030(data) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeGB18030(_ data: Data) -> String? {
        let cfEnc = CFStringEncodings.GB_18030_2000
        let nsEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue))
        return String(data: data, encoding: String.Encoding(rawValue: nsEnc))
    }
}

// MARK: - 轻量 DOM 解析器（单实例空白 WKWebView + DOMParser，相当于 BeautifulSoup）
@MainActor
private final class FastChapterScraper {
    struct ParseOutput {
        let content: String
        let nextURL: String
    }

    nonisolated let userAgent: String
    nonisolated let referer: String
    private let parserWebView: WKWebView

    private static let domParserJS = #"""
    window.__gnoixFastParse = function(html, baseURL, contentSel, removeSel, nextSel) {
      try {
        const doc = new DOMParser().parseFromString(html, 'text/html');
        const defaultNoise = 'script, style, ins, .review-count, .comment-count, .j_chapterCount, [class*="review-num"], [class*="comment"]';
        const mergedRemove = removeSel ? (removeSel + ', ' + defaultNoise) : defaultNoise;

        function normalizeText(raw) {
          if (!raw) return '';
          return raw
            .replace(/\r\n/g, '\n')
            .replace(/\u00a0/g, ' ')
            .replace(/[ \t]+\n/g, '\n')
            .replace(/\n{3,}/g, '\n\n')
            .trim();
        }

        function extractRichText(el) {
          if (!el) return '';
          const clone = el.cloneNode(true);
          try { clone.querySelectorAll(mergedRemove).forEach(n => n.remove()); } catch (_) {}
          clone.querySelectorAll('br').forEach(br => br.replaceWith('\n'));
          clone.querySelectorAll('p, div, h1, h2, h3, li').forEach(b => {
            b.appendChild(doc.createTextNode('\n\n'));
          });
          return normalizeText(clone.textContent || '');
        }

        let content = '';
        if (contentSel) {
          const nodes = Array.from(doc.querySelectorAll(contentSel));
          if (nodes.length > 0) {
            const parts = nodes.map(extractRichText).filter(t => t.length > 0);
            content = normalizeText(parts.join('\n\n'));
          }
        }

        let nextURL = '';
        if (nextSel) {
          const a = doc.querySelector(nextSel);
          const href = a && a.getAttribute('href');
          if (href) {
            try { nextURL = new URL(href, baseURL).href; } catch (_) {}
          }
        }
        return JSON.stringify({ content, nextURL });
      } catch (e) {
        return JSON.stringify({ content: '', nextURL: '' });
      }
    };
    """#

    init(userAgent: String, referer: String) {
        self.userAgent = userAgent
        self.referer = referer
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        self.parserWebView = wv
        wv.loadHTMLString("<html><head></head><body></body></html>", baseURL: nil)
    }

    func loadWebViewCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { cont in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                cont.resume(returning: cookies)
            }
        }
    }

    func parseHTML(
        html: String,
        baseURL: String,
        contentSelector: String,
        removeSelectors: String,
        nextPageSelector: String
    ) async throws -> ParseOutput {
        // 确保 DOMParser 工具函数已注入
        _ = try? await parserWebView.evaluateJavaScript(Self.domParserJS)

        let raw = try await parserWebView.callAsyncJavaScript(
            "return window.__gnoixFastParse(html, baseURL, contentSel, removeSel, nextSel);",
            arguments: [
                "html": html,
                "baseURL": baseURL,
                "contentSel": contentSelector,
                "removeSel": removeSelectors,
                "nextSel": nextPageSelector
            ],
            in: nil,
            contentWorld: .page
        ) as? String ?? "{}"

        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return ParseOutput(content: "", nextURL: "")
        }
        return ParseOutput(
            content: dict["content"] ?? "",
            nextURL: dict["nextURL"] ?? ""
        )
    }

    struct CatalogParseOutput {
        let items: [(title: String, url: String)]
        let nextURL: String
    }

    private static let domCatalogParserJS = #"""
    window.__gnoixFastCatalog = function(html, baseURL, listSel, nextSel) {
      try {
        const doc = new DOMParser().parseFromString(html, 'text/html');
        const out = [];
        const seen = new Set();
        doc.querySelectorAll(listSel).forEach(node => {
          const a = node.tagName === 'A' ? node : node.querySelector('a');
          if (!a) return;
          const rawHref = a.getAttribute('href') || '';
          if (!rawHref || rawHref.startsWith('javascript:')) return;
          let abs = rawHref;
          try { abs = new URL(rawHref, baseURL).href; } catch (_) {}
          if (seen.has(abs)) return;
          const title = (a.innerText || a.textContent || '').replace(/\s+/g, ' ').trim();
          if (!title) return;
          seen.add(abs);
          out.push({ title, url: abs });
        });
        let nextURL = '';
        if (nextSel) {
          const nextEl = doc.querySelector(nextSel);
          const a = nextEl && (nextEl.tagName === 'A' ? nextEl : nextEl.closest('a') || nextEl.querySelector('a'));
          const rawNext = a && a.getAttribute('href');
          if (rawNext && !rawNext.startsWith('javascript:')) {
            try { nextURL = new URL(rawNext, baseURL).href; } catch (_) {}
          }
        }
        return JSON.stringify({ items: out, nextURL });
      } catch (e) {
        return JSON.stringify({ items: [], nextURL: '' });
      }
    };
    """#

    func parseCatalogHTML(
        html: String,
        baseURL: String,
        listSelector: String,
        nextPageSelector: String
    ) async throws -> CatalogParseOutput {
        _ = try? await parserWebView.evaluateJavaScript(Self.domCatalogParserJS)
        let raw = try await parserWebView.callAsyncJavaScript(
            "return window.__gnoixFastCatalog(html, baseURL, listSel, nextSel);",
            arguments: [
                "html": html,
                "baseURL": baseURL,
                "listSel": listSelector,
                "nextSel": nextPageSelector
            ],
            in: nil,
            contentWorld: .page
        ) as? String ?? "{}"

        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return CatalogParseOutput(items: [], nextURL: "")
        }
        let arr = dict["items"] as? [[String: String]] ?? []
        let items = arr.map { (title: $0["title"] ?? "", url: $0["url"] ?? "") }
        return CatalogParseOutput(items: items, nextURL: dict["nextURL"] as? String ?? "")
    }
}

// MARK: - 兜底抓取器：仅对 HTTP 失败/纯 JS 渲染的单章启用完整 WebView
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
        guard let url = URL(string: urlString) else { return "" }
        try await load(url: url)
        try? await Task.sleep(nanoseconds: 250_000_000)

        let js = "window.__gnoixNP ? window.__gnoixNP.extractContent(\(NovelParserViewModel.jsString(contentSelector)), \(NovelParserViewModel.jsString(removeSelectors)), \(NovelParserViewModel.jsString(nextPageSelector))) : '{}';"
        let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return ""
        }
        return dict["content"] ?? ""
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
        wv.uiDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        viewModel.webView = wv
        return wv
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {}

    public final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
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
                viewModel.refreshUserAgent()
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

        // 拦截 target="_blank" 链接（如起点目录页章节链接），在当前 WebView 内直接打开
        public func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
