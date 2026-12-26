import Foundation
import WebKit
import SwiftUI

// MARK: - 定位预览结果
public struct PickedElementInfo: Equatable {
    public let selector: String
    public let tag: String
    public let text: String
    public let href: String
    public let matchCount: Int
}

// MARK: - WebView 控制器（主界面 + 阅读模式标记 + 极速 HTTP 并发抓取 + 独立正文缓存）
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
    @Published public var pendingPickInfo: PickedElementInfo? = nil

    @Published public var rule: NovelSiteRule = NovelSiteRule(domain: "")
    @Published public var book: NovelBook = NovelBook(sourceURL: "", domain: "")

    // 性能优化：正文单独存放在非 Published 字典中，避免每次后台预加载都重绘整个章节列表！
    public private(set) var chapterContents: [String: String] = [:]
    @Published public var fetchedURLs: Set<String> = []
    @Published public var errorURLs: [String: String] = [:]

    // 当前阅读器展示的内容（仅更新阅读器自身，不触发目录列表重排）
    @Published public var activeReaderIndex: Int = 0
    @Published public var activeReaderText: String = ""
    @Published public var activeReaderError: String? = nil
    @Published public var isFetchingSingleChapter: Bool = false

    // Legado 同款阅读设置、净化替换规则、书签
    @Published public var readerSettings: ReaderSettings = NovelStorage.shared.loadReaderSettings() {
        didSet { NovelStorage.shared.saveReaderSettings(readerSettings) }
    }
    @Published public var replaceRules: [ReplaceRule] = NovelStorage.shared.loadReplaceRules() {
        didSet { NovelStorage.shared.saveReplaceRules(replaceRules) }
    }
    @Published public var bookmarks: [BookBookmark] = []

    public var bookStorageKey: String {
        book.sourceURL.isEmpty ? rule.domain : book.sourceURL
    }

    public func isBookmarked(at index: Int) -> Bool {
        guard book.chapters.indices.contains(index) else { return false }
        let u = book.chapters[index].url
        return bookmarks.contains { $0.chapterURL == u }
    }

    public func toggleBookmark(at index: Int) {
        guard book.chapters.indices.contains(index) else { return }
        let ch = book.chapters[index]
        if let existing = bookmarks.firstIndex(where: { $0.chapterURL == ch.url }) {
            bookmarks.remove(at: existing)
        } else {
            bookmarks.insert(BookBookmark(chapterIndex: index, chapterTitle: ch.title, chapterURL: ch.url), at: 0)
        }
        NovelStorage.shared.saveBookmarks(bookmarks, bookKey: bookStorageKey)
    }

    public func loadBookMetaExtras() {
        bookmarks = NovelStorage.shared.loadBookmarks(bookKey: bookStorageKey)
        if let savedIdx = NovelStorage.shared.loadProgress(bookKey: bookStorageKey),
           book.chapters.indices.contains(savedIdx) {
            activeReaderIndex = savedIdx
        }
    }

    public func forceRefetchCurrentChapter() {
        guard book.chapters.indices.contains(activeReaderIndex) else { return }
        let u = book.chapters[activeReaderIndex].url
        chapterContents.removeValue(forKey: u)
        fetchedURLs.remove(u)
        errorURLs.removeValue(forKey: u)
        openChapterForReading(at: activeReaderIndex)
    }

    // MARK: - 书架管理（含磁盘持久化）
    public func isInBookshelf() -> Bool {
        let key = bookStorageKey
        return !key.isEmpty && bookshelf.contains { $0.id == key }
    }

    public func saveCurrentBookToBookshelf() {
        guard !book.chapters.isEmpty else {
            statusMessage = "请先抓取目录后再加入书架"
            return
        }
        let key = bookStorageKey
        NovelStorage.shared.saveChapterCache(bookKey: key, contents: chapterContents)
        let entry = BookshelfBook(
            book: book,
            domain: rule.domain,
            contentSelector: rule.contentSelector,
            cachedCount: fetchedURLs.count,
            lastChapterIndex: activeReaderIndex,
            updatedAt: Date()
        )
        if let idx = bookshelf.firstIndex(where: { $0.id == entry.id }) {
            bookshelf[idx] = entry
        } else {
            bookshelf.insert(entry, at: 0)
        }
        bookshelf.sort { $0.updatedAt > $1.updatedAt }
        NovelStorage.shared.saveBookshelf(bookshelf)
        statusMessage = "已保存到书架（已缓存 \(fetchedURLs.count)/\(book.chapters.count) 章）"
    }

    public func openFromBookshelf(_ entry: BookshelfBook) {
        stopBatchFetch()
        book = entry.book
        let key = entry.id
        if let savedRule = NovelStorage.shared.loadRules()[entry.domain] {
            rule = savedRule
        } else {
            var r = NovelSiteRule(domain: entry.domain)
            r.contentSelector = entry.contentSelector
            rule = r
        }
        let cached = NovelStorage.shared.loadChapterCache(bookKey: key)
        chapterContents = cached
        fetchedURLs = Set(cached.keys)
        errorURLs = [:]
        currentURLString = entry.book.sourceURL
        urlInput = entry.book.sourceURL
        loadBookMetaExtras()
        if book.chapters.indices.contains(entry.lastChapterIndex) {
            activeReaderIndex = entry.lastChapterIndex
        }
        batchStartChapter = 1
        batchEndChapter = min(max(1, book.chapters.count), 20)
        step = .result
        isPickMode = false
        statusMessage = "已从书架打开「\(book.title)」"
    }

    public func removeFromBookshelf(_ entry: BookshelfBook) {
        bookshelf.removeAll { $0.id == entry.id }
        NovelStorage.shared.saveBookshelf(bookshelf)
        NovelStorage.shared.deleteChapterCache(bookKey: entry.id)
    }

    public func persistCacheIfInBookshelf() {
        guard isInBookshelf() else { return }
        saveCurrentBookToBookshelf()
    }

    // MARK: - 书内全文搜索（搜索已缓存章节）
    public struct SearchHit: Identifiable {
        public let id = UUID()
        public let chapterIndex: Int
        public let chapterTitle: String
        public let snippet: String
    }

    public func searchCachedChapters(query: String) -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var hits: [SearchHit] = []
        for (idx, ch) in book.chapters.enumerated() {
            guard let text = chapterContents[ch.url],
                  let range = text.range(of: q, options: [.caseInsensitive]) else { continue }
            let start = text.index(range.lowerBound, offsetBy: -18, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 36, limitedBy: text.endIndex) ?? text.endIndex
            let snippet = String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
            hits.append(SearchHit(chapterIndex: idx, chapterTitle: ch.title, snippet: snippet))
            if hits.count >= 80 { break }
        }
        return hits
    }

    @Published public var statusMessage: String = "输入小说网站网址并打开，点击右上角「阅读模式」标记规则"
    @Published public var previewText: String = ""

    // 批量 / 范围抓取与边读边预加载状态
    @Published public var isBatchFetching: Bool = false
    @Published public var batchProgress: Double = 0
    @Published public var batchDelaySeconds: Double = 0.5
    @Published public var preloadDelaySeconds: Double = 1.0
    @Published public var maxConcurrency: Int = 3
    @Published public var batchStartChapter: Int = 1
    @Published public var batchEndChapter: Int = 20
    @Published public var preloadAheadCount: Int = 5
    @Published public var bookshelf: [BookshelfBook] = NovelStorage.shared.loadBookshelf()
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
            isPickMode = false
            pendingPickInfo = nil
            syncPickModeToWeb()
            if newStep == .content,
               let firstChapter = book.chapters.first,
               !book.chapters.contains(where: { $0.url == currentURLString }),
               let url = URL(string: firstChapter.url) {
                urlInput = firstChapter.url
                webView?.load(URLRequest(url: url))
                statusMessage = "已自动打开第 1 章：\(firstChapter.title)"
            }
        }
    }

    // MARK: - 标记模式（支持 扩大 / 缩小 / 确定 / 取消）
    public func startMarking(field: PickField) {
        activeField = field
        pendingPickInfo = nil
        switch field {
        case .bookTitle, .author, .intro: step = .detail
        case .chapterList, .catalogNextPage: step = .catalog
        case .contentBody, .prevPage, .nextPage: step = .content
        }
        setPickMode(true)
    }

    public func setPickMode(_ enabled: Bool) {
        isPickMode = enabled
        if !enabled { pendingPickInfo = nil }
        syncPickModeToWeb()
        statusMessage = enabled ? "请在网页中点击「\(activeField.rawValue)」" : "定位已关闭，可正常浏览翻页"
    }

    public func expandSelection() {
        webView?.evaluateJavaScript("window.__gnoixNP && window.__gnoixNP.expand();", completionHandler: nil)
    }

    public func shrinkSelection() {
        webView?.evaluateJavaScript("window.__gnoixNP && window.__gnoixNP.shrink();", completionHandler: nil)
    }

    public func confirmSelection() {
        webView?.evaluateJavaScript("window.__gnoixNP && window.__gnoixNP.confirmSelection();", completionHandler: nil)
    }

    public func cancelSelection() {
        isPickMode = false
        pendingPickInfo = nil
        webView?.evaluateJavaScript("window.__gnoixNP && window.__gnoixNP.cancelSelection();", completionHandler: nil)
        statusMessage = "已取消标记"
    }

    public func clearMarker(for field: PickField) {
        rule.setSelector("", for: field)
        NovelStorage.shared.saveRule(rule)
        statusMessage = "已清除「\(field.rawValue)」标记"
    }

    public func clearCurrentRule() {
        let domain = rule.domain
        NovelStorage.shared.deleteRule(domain: domain)
        rule = NovelSiteRule(domain: domain)
        statusMessage = "已删除当前站点规则"
    }

    public func selectField(_ field: PickField) {
        activeField = field
        if isPickMode {
            syncPickModeToWeb()
        } else {
            let sel = rule.selector(for: field)
            if !sel.isEmpty { highlightSelector(sel) }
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
                Task { @MainActor in self?.cachedUserAgent = ua }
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
        if book.title.isEmpty && !pageTitle.isEmpty {
            book.title = pageTitle
        }
    }

    fileprivate func handlePickEvent(stage: String, info: PickedElementInfo) {
        if stage == "preview" {
            pendingPickInfo = info
            statusMessage = "已选中：\(info.selector)（匹配 \(info.matchCount) 项），可点「扩大/缩小/确定」"
        } else {
            rule.setSelector(info.selector, for: activeField)
            NovelStorage.shared.saveRule(rule)
            statusMessage = "已标记「\(activeField.rawValue)」（匹配 \(info.matchCount) 项）"
            if !info.text.isEmpty { previewText = info.text }
            pendingPickInfo = nil
            isPickMode = false
        }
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
                if let dt = dict["title"], !dt.isEmpty { self.book.title = dt }
                self.book.author = dict["author"] ?? ""
                self.book.intro = dict["intro"] ?? ""
                self.book.updatedAt = Date()
                self.previewText = "书名：\(self.book.title)\n作者：\(self.book.author)\n简介：\(self.book.intro)"
                self.statusMessage = "已抓取小说简介"
            }
        }
    }

    // MARK: - 自动抓取：2. 目录页章节标题（支持目录下一页自动翻页）
    public func scrapeCatalog(autoOpenReader: Bool = false) {
        let sel = rule.chapterLinkSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sel.isEmpty else {
            statusMessage = "请先标记「目录列表」"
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
                    self.statusMessage = "目录解析为空，请重新标记目录列表"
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

                var nextURL = payload["nextURL"] as? String ?? ""
                var pageNum = 1
                if !nextSel.isEmpty && !nextURL.isEmpty {
                    let scraper = FastChapterScraper(userAgent: self.cachedUserAgent, referer: self.currentURLString)
                    let cookies = await scraper.loadWebViewCookies()
                    var visitedPages = Set<String>([self.currentURLString])
                    while !nextURL.isEmpty, pageNum < 50, !visitedPages.contains(nextURL) {
                        visitedPages.insert(nextURL)
                        pageNum += 1
                        self.statusMessage = "自动翻页抓取目录第 \(pageNum) 页（已获取 \(collected.count) 章）…"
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
                              ) else { break }
                        var added = 0
                        for item in parsed.items {
                            if !item.url.isEmpty && !item.title.isEmpty && !seenURLs.contains(item.url) {
                                seenURLs.insert(item.url)
                                collected.append((title: item.title, url: item.url))
                                added += 1
                            }
                        }
                        if added == 0 { break }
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
                    self.loadBookMetaExtras()
                }
                let sample = self.book.chapters.prefix(6).map { "\($0.index). \($0.title)" }.joined(separator: "\n")
                self.previewText = "共抓取 \(pageNum) 页 / \(self.book.chapters.count) 章\n" + sample
                self.statusMessage = "已抓取 \(pageNum) 页共 \(self.book.chapters.count) 章"
                if autoOpenReader && !self.book.chapters.isEmpty {
                    self.switchStep(.result)
                }
            }
        }
    }

    // MARK: - 自动抓取：3. 预览当前正文页
    public func scrapeCurrentContent() {
        let c = rule.contentSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else {
            statusMessage = "请先标记「章节正文」"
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
                self.previewText = String(content.prefix(600))
                if !content.isEmpty {
                    self.chapterContents[self.currentURLString] = content
                    self.fetchedURLs.insert(self.currentURLString)
                }
                self.statusMessage = "正文抓取成功，共 \(content.count) 字"
            }
        }
    }

    // MARK: - 极速批量 / 自定义范围抓取
    public func startBatchFetch(rangeOnly: Bool = false) {
        guard !book.chapters.isEmpty else {
            statusMessage = "请先在「目录页」抓取章节列表"
            return
        }
        let contentSel = rule.contentSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contentSel.isEmpty else {
            statusMessage = "请先标记「章节正文」"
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
        let delayNs = UInt64(max(0.05, preloadDelaySeconds) * 1_000_000_000)

        let total = book.chapters.count
        let lower = rangeOnly ? max(0, min(total - 1, batchStartChapter - 1)) : 0
        let upper = rangeOnly ? max(lower, min(total - 1, batchEndChapter - 1)) : total - 1
        let targetIndices = Array(lower...upper)
        let chapterURLs = book.chapters.map(\.url)
        let chapterTitles = book.chapters.map(\.title)
        let pendingIndices = targetIndices.filter { !fetchedURLs.contains(chapterURLs[$0]) }
        let targetTotal = targetIndices.count

        Task { @MainActor in
            var completed = targetTotal - pendingIndices.count
            var fallbackCount = 0
            batchProgress = targetTotal > 0 ? Double(completed) / Double(targetTotal) : 1
            let allCookies = await scraper.loadWebViewCookies()
            var nextCursor = 0

            await withTaskGroup(of: (Int, Result<String, Error>).self) { group in
                @MainActor
                func enqueueNext() {
                    guard !stopBatchFlag, nextCursor < pendingIndices.count else { return }
                    let idx = pendingIndices[nextCursor]
                    nextCursor += 1
                    let urlString = chapterURLs[idx]
                    group.addTask {
                        do {
                            let html = try await FastHTTPClient.fetchHTML(
                                urlString: urlString,
                                userAgent: scraper.userAgent,
                                referer: scraper.referer,
                                cookies: allCookies
                            )
                            let parsed = try await scraper.parseHTML(
                                html: html,
                                baseURL: urlString,
                                contentSelector: contentSel,
                                removeSelectors: removeSel,
                                nextPageSelector: nextSel
                            )
                            var finalText = parsed.content
                            if !finalText.isEmpty, !parsed.nextURL.isEmpty,
                               parsed.nextURL.contains("_"), parsed.nextURL != urlString {
                                var curNext = parsed.nextURL
                                var visited = Set<String>([urlString])
                                var pageLimit = 6
                                while !curNext.isEmpty, pageLimit > 0, !visited.contains(curNext) {
                                    visited.insert(curNext)
                                    pageLimit -= 1
                                    if let nHTML = try? await FastHTTPClient.fetchHTML(
                                        urlString: curNext,
                                        userAgent: scraper.userAgent,
                                        referer: urlString,
                                        cookies: allCookies
                                    ),
                                       let nParsed = try? await scraper.parseHTML(
                                        html: nHTML,
                                        baseURL: curNext,
                                        contentSelector: contentSel,
                                        removeSelectors: removeSel,
                                        nextPageSelector: nextSel
                                    ) {
                                        if !nParsed.content.isEmpty { finalText += "\n\n" + nParsed.content }
                                        curNext = (nParsed.nextURL.contains("_") && nParsed.nextURL != curNext) ? nParsed.nextURL : ""
                                    } else { break }
                                }
                            }
                            if delayNs > 0 { try? await Task.sleep(nanoseconds: delayNs) }
                            return (idx, .success(finalText))
                        } catch {
                            return (idx, .failure(error))
                        }
                    }
                }

                for _ in 0..<min(concurrency, pendingIndices.count) { enqueueNext() }

                for await (idx, result) in group {
                    let url = chapterURLs[idx]
                    var needsFallback = false
                    switch result {
                    case .success(let text):
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            needsFallback = true
                        } else {
                            let resolved = await ImageOCRHelper.resolveImagePlaceholders(
                                in: text,
                                enableOCR: readerSettings.enableImageOCR,
                                userAgent: scraper.userAgent,
                                referer: scraper.referer,
                                cookies: allCookies
                            )
                            chapterContents[url] = resolved.isEmpty ? text : resolved
                            fetchedURLs.insert(url)
                            errorURLs.removeValue(forKey: url)
                        }
                    case .failure(let error):
                        errorURLs[url] = error.localizedDescription
                        needsFallback = true
                    }

                    if needsFallback && !stopBatchFlag {
                        fallbackCount += 1
                        if self.fallbackFetcher == nil { self.fallbackFetcher = HiddenChapterFetcher() }
                        if let fbText = try? await self.fallbackFetcher?.fetchChapter(
                            urlString: url,
                            contentSelector: contentSel,
                            removeSelectors: removeSel,
                            nextPageSelector: nextSel
                        ), !fbText.isEmpty {
                            chapterContents[url] = fbText
                            fetchedURLs.insert(url)
                            errorURLs.removeValue(forKey: url)
                        }
                    }

                    completed += 1
                    batchProgress = targetTotal > 0 ? Double(completed) / Double(targetTotal) : 1
                    let tag = fallbackCount > 0 ? "极速+\(fallbackCount)兜底" : "极速×\(concurrency)"
                    statusMessage = "[\(tag)] \(completed)/\(targetTotal)：\(chapterTitles[idx])"
                    if !stopBatchFlag { enqueueNext() }
                }
            }

            isBatchFetching = false
            fastScraper = nil
            fallbackFetcher = nil
            persistCacheIfInBookshelf()
            statusMessage = stopBatchFlag
                ? "已暂停：已缓存 \(fetchedURLs.count)/\(total) 章"
                : "抓取完成：已缓存 \(fetchedURLs.count)/\(total) 章"
        }
    }

    public func stopBatchFetch() {
        stopBatchFlag = true
        preloadTask?.cancel()
        preloadTask = nil
    }

    // MARK: - 阅读模式：即点即读 + 后台静默预加载后续 N 章（零列表卡顿）
    public func openChapterForReading(at index: Int) {
        guard book.chapters.indices.contains(index) else { return }
        activeReaderIndex = index
        NovelStorage.shared.saveProgress(bookKey: bookStorageKey, chapterIndex: index)
        let url = book.chapters[index].url

        if let cached = chapterContents[url], !cached.isEmpty {
            activeReaderText = cached
            activeReaderError = nil
            isFetchingSingleChapter = false
            let sel = rule.contentSelector.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sel.isEmpty { triggerPreloadAhead(from: index + 1, contentSelector: sel) }
            return
        }

        activeReaderText = ""
        activeReaderError = nil
        let contentSel = rule.contentSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contentSel.isEmpty else {
            activeReaderError = "请先点击右上角「阅读模式」标记章节正文"
            isFetchingSingleChapter = false
            return
        }

        isFetchingSingleChapter = true
        Task { @MainActor in
            await fetchSingleChapter(at: index, contentSelector: contentSel)
            if activeReaderIndex == index {
                if let text = chapterContents[url], !text.isEmpty {
                    activeReaderText = text
                    activeReaderError = nil
                } else {
                    activeReaderError = errorURLs[url] ?? "抓取失败，请点击重试"
                }
                isFetchingSingleChapter = false
            }
            triggerPreloadAhead(from: index + 1, contentSelector: contentSel)
        }
    }

    private func triggerPreloadAhead(from startIndex: Int, contentSelector: String) {
        preloadTask?.cancel()
        let count = max(0, preloadAheadCount)
        guard count > 0 else { return }
        let endIndex = min(book.chapters.count - 1, startIndex + count - 1)
        guard startIndex <= endIndex else { return }

        let delayNs = UInt64(max(0.1, preloadDelaySeconds) * 1_000_000_000)
        preloadTask = Task { @MainActor in
            for idx in startIndex...endIndex {
                if Task.isCancelled || isBatchFetching { break }
                let url = book.chapters[idx].url
                if fetchedURLs.contains(url) { continue }
                await fetchSingleChapter(at: idx, contentSelector: contentSelector)
                if delayNs > 0 { try? await Task.sleep(nanoseconds: delayNs) }
            }
            persistCacheIfInBookshelf()
        }
    }

    private func fetchSingleChapter(at index: Int, contentSelector: String) async {
        guard book.chapters.indices.contains(index) else { return }
        let urlString = book.chapters[index].url
        let removeSel = rule.removeSelectors
        let nextSel = rule.nextPageSelector

        if fastScraper == nil {
            fastScraper = FastChapterScraper(userAgent: cachedUserAgent, referer: currentURLString)
        }
        guard let scraper = fastScraper else { return }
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
            let resolved = await ImageOCRHelper.resolveImagePlaceholders(
                in: parsed.content,
                enableOCR: readerSettings.enableImageOCR,
                userAgent: scraper.userAgent,
                referer: scraper.referer,
                cookies: cookies
            )
            if !resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chapterContents[urlString] = resolved
                fetchedURLs.insert(urlString)
                errorURLs.removeValue(forKey: urlString)
                return
            }
        } catch {}

        if fallbackFetcher == nil { fallbackFetcher = HiddenChapterFetcher() }
        if let fbText = try? await fallbackFetcher?.fetchChapter(
            urlString: urlString,
            contentSelector: contentSelector,
            removeSelectors: removeSel,
            nextPageSelector: nextSel
        ), !fbText.isEmpty {
            chapterContents[urlString] = fbText
            fetchedURLs.insert(urlString)
            errorURLs.removeValue(forKey: urlString)
        } else {
            errorURLs[urlString] = "抓取失败，可重试"
        }
    }

    // MARK: - 导出 TXT / JSON
    public func exportTXTURL() -> URL? {
        let name = (book.title.isEmpty ? "novel" : book.title).replacingOccurrences(of: "/", with: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).txt")
        do {
            let settings = readerSettings
            let activeRules = replaceRules
            try book.renderTXT(contents: chapterContents, transform: { settings.formatText($0, rules: activeRules) })
                .write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            statusMessage = "导出 TXT 失败：\(error.localizedDescription)"
            return nil
        }
    }

    public func exportJSONURL() -> URL? {
        let name = (book.title.isEmpty ? "novel" : book.title).replacingOccurrences(of: "/", with: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).json")
        let payload = NovelExportPayload(
            title: book.title,
            author: book.author,
            intro: book.intro,
            sourceURL: book.sourceURL,
            chapters: book.chapters.map {
                NovelExportPayload.ExportChapter(
                    index: $0.index,
                    title: $0.title,
                    url: $0.url,
                    content: chapterContents[$0.url]
                )
            }
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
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

// MARK: - 纯 HTTP 抓取器（UTF-8 / GB18030 自动识别）
private enum FastHTTPClient {
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static func fetchHTML(urlString: String, userAgent: String, referer: String, cookies: [HTTPCookie]) async throws -> String {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if let host = url.host?.lowercased(), !cookies.isEmpty {
            let matched = cookies.filter { cookie in
                let dom = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return host == dom || host.hasSuffix("." + dom)
            }
            if !matched.isEmpty, let header = HTTPCookie.requestHeaderFields(with: matched)["Cookie"] {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
        }
        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return decodeHTML(data: data, response: response)
    }

    private static func decodeHTML(data: Data, response: URLResponse) -> String {
        if let encName = response.textEncodingName?.lowercased() {
            if encName.contains("gb"), let s = decodeGB18030(data) { return s }
            if encName.contains("utf"), let s = String(data: data, encoding: .utf8) { return s }
        }
        if let headASCII = String(data: data.prefix(1024), encoding: .ascii)?.lowercased(),
           (headASCII.contains("charset=gb") || headASCII.contains("charset=\"gb") || headASCII.contains("charset='gb")),
           let s = decodeGB18030(data) {
            return s
        }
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

// MARK: - 轻量 DOM 解析器（单实例空白 WKWebView + DOMParser）
@MainActor
private final class FastChapterScraper {
    struct ParseOutput {
        let content: String
        let nextURL: String
    }

    struct CatalogParseOutput {
        let items: [(title: String, url: String)]
        let nextURL: String
    }

    nonisolated let userAgent: String
    nonisolated let referer: String
    private let parserWebView: WKWebView
    private var didInjectJS = false

    private static let domHelperJS = #"""
    window.__gnoixFastParse = function(html, baseURL, contentSel, removeSel, nextSel) {
      try {
        const doc = new DOMParser().parseFromString(html, 'text/html');
        const defaultNoise = 'script, style, ins, .review-count, .comment-count, .j_chapterCount, [class*="review-num"], [class*="comment"]';
        const mergedRemove = removeSel ? (removeSel + ', ' + defaultNoise) : defaultNoise;
        function norm(raw) {
          return (raw || '').replace(/\r\n/g, '\n').replace(/\u00a0/g, ' ').replace(/[ \t]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
        }
        function rich(el) {
          if (!el) return '';
          const clone = el.cloneNode(true);
          try { clone.querySelectorAll(mergedRemove).forEach(n => n.remove()); } catch (_) {}
          clone.querySelectorAll('img').forEach(img => {
            const rawSrc = img.getAttribute('data-src') || img.getAttribute('data-original') || img.getAttribute('data-echo') || img.getAttribute('src') || '';
            if (!rawSrc || rawSrc.startsWith('data:image/svg')) { img.remove(); return; }
            let abs = rawSrc;
            try { abs = new URL(rawSrc, baseURL).href; } catch (_) {}
            img.replaceWith(doc.createTextNode('\n__GNOIX_IMG__' + abs + '\n'));
          });
          clone.querySelectorAll('br').forEach(br => br.replaceWith('\n'));
          clone.querySelectorAll('p, div, h1, h2, h3, li').forEach(b => b.appendChild(doc.createTextNode('\n\n')));
          return norm(clone.textContent || '');
        }
        let content = '';
        if (contentSel) {
          const nodes = Array.from(doc.querySelectorAll(contentSel));
          if (nodes.length > 0) content = norm(nodes.map(rich).filter(Boolean).join('\n\n'));
        }
        let nextURL = '';
        if (nextSel) {
          const a = doc.querySelector(nextSel);
          const href = a && a.getAttribute('href');
          if (href) { try { nextURL = new URL(href, baseURL).href; } catch (_) {} }
        }
        return JSON.stringify({ content, nextURL });
      } catch (_) { return JSON.stringify({ content: '', nextURL: '' }); }
    };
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
      } catch (_) { return JSON.stringify({ items: [], nextURL: '' }); }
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
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
    }

    private func ensureHelper() async {
        if didInjectJS { return }
        _ = try? await parserWebView.evaluateJavaScript(Self.domHelperJS)
        didInjectJS = true
    }

    func parseHTML(html: String, baseURL: String, contentSelector: String, removeSelectors: String, nextPageSelector: String) async throws -> ParseOutput {
        await ensureHelper()
        let raw = try await parserWebView.callAsyncJavaScript(
            "return window.__gnoixFastParse(html, baseURL, contentSel, removeSel, nextSel);",
            arguments: ["html": html, "baseURL": baseURL, "contentSel": contentSelector, "removeSel": removeSelectors, "nextSel": nextPageSelector],
            in: nil, contentWorld: .page
        ) as? String ?? "{}"
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return ParseOutput(content: "", nextURL: "")
        }
        return ParseOutput(content: dict["content"] ?? "", nextURL: dict["nextURL"] ?? "")
    }

    func parseCatalogHTML(html: String, baseURL: String, listSelector: String, nextPageSelector: String) async throws -> CatalogParseOutput {
        await ensureHelper()
        let raw = try await parserWebView.callAsyncJavaScript(
            "return window.__gnoixFastCatalog(html, baseURL, listSel, nextSel);",
            arguments: ["html": html, "baseURL": baseURL, "listSel": listSelector, "nextSel": nextPageSelector],
            in: nil, contentWorld: .page
        ) as? String ?? "{}"
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return CatalogParseOutput(items: [], nextURL: "")
        }
        let arr = dict["items"] as? [[String: String]] ?? []
        return CatalogParseOutput(items: arr.map { (title: $0["title"] ?? "", url: $0["url"] ?? "") }, nextURL: dict["nextURL"] as? String ?? "")
    }
}

// MARK: - 兜底 WebView 抓取器
@MainActor
private final class HiddenChapterFetcher: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var continuation: CheckedContinuation<Void, Error>?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let userContent = WKUserContentController()
        userContent.addUserScript(WKUserScript(source: DOMInspectorJS.bootstrapScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController = userContent
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
    }

    func fetchChapter(urlString: String, contentSelector: String, removeSelectors: String, nextPageSelector: String) async throws -> String {
        guard let url = URL(string: urlString) else { return "" }
        try await load(url: url)
        try? await Task.sleep(nanoseconds: 250_000_000)
        let js = "window.__gnoixNP ? window.__gnoixNP.extractContent(\(NovelParserViewModel.jsString(contentSelector)), \(NovelParserViewModel.jsString(removeSelectors)), \(NovelParserViewModel.jsString(nextPageSelector))) : '{}';"
        let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return "" }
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

    public func makeCoordinator() -> Coordinator { Coordinator(viewModel: viewModel) }

    public func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: DOMInspectorJS.bootstrapScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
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
        init(viewModel: NovelParserViewModel) { self.viewModel = viewModel }

        public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "gnoixNP",
                  let body = message.body as? [String: Any],
                  let stage = body["type"] as? String,
                  (stage == "preview" || stage == "picked") else { return }
            let info = PickedElementInfo(
                selector: body["selector"] as? String ?? "",
                tag: body["tag"] as? String ?? "",
                text: body["text"] as? String ?? "",
                href: body["href"] as? String ?? "",
                matchCount: body["matchCount"] as? Int ?? 0
            )
            Task { @MainActor in viewModel.handlePickEvent(stage: stage, info: info) }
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
