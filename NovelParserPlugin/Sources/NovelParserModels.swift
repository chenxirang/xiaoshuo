import Foundation

// MARK: - 抓取步骤
public enum ParseStep: Int, CaseIterable, Identifiable {
    case detail = 0
    case catalog = 1
    case content = 2
    case result = 3
    case about = 4

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .detail: return "1.详情页"
        case .catalog: return "2.目录页"
        case .content: return "3.正文页"
        case .result: return "4.阅读导出"
        case .about: return "5.关于"
        }
    }
}

// MARK: - 当前定位目标字段
public enum PickField: String, CaseIterable, Identifiable {
    case bookTitle = "书名"
    case author = "作者"
    case intro = "简介"
    case chapterList = "目录列表"
    case catalogNextPage = "目录下一页"
    case contentBody = "章节正文"
    case prevPage = "上一页"
    case nextPage = "下一页"

    public var id: String { rawValue }

    public var markerBanner: String {
        switch self {
        case .bookTitle: return "标记书名"
        case .author: return "标记作者"
        case .intro: return "标记简介"
        case .chapterList: return "标记目录列表"
        case .catalogNextPage: return "标记目录下一页"
        case .contentBody: return "标记章节正文"
        case .prevPage: return "标记上一页"
        case .nextPage: return "标记下一页"
        }
    }

    public static func fields(for step: ParseStep) -> [PickField] {
        switch step {
        case .detail: return [.bookTitle, .author, .intro]
        case .catalog: return [.chapterList, .catalogNextPage]
        case .content: return [.contentBody, .prevPage, .nextPage]
        case .result, .about: return []
        }
    }
}

// MARK: - 站点解析规则（按域名保存，向后兼容旧规则）
public struct NovelSiteRule: Codable, Identifiable, Equatable {
    public var id: String { domain }
    public var domain: String
    public var titleSelector: String = ""
    public var authorSelector: String = ""
    public var introSelector: String = ""
    public var chapterLinkSelector: String = ""
    public var catalogNextPageSelector: String = ""
    public var contentSelector: String = ""
    public var prevPageSelector: String = ""
    public var nextPageSelector: String = ""
    public var removeSelectors: String = "script, style, ins, .ads, .ad, [id*='ad']"
    public var updatedAt: Date = Date()

    public init(domain: String) {
        self.domain = domain
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        domain = try c.decode(String.self, forKey: .domain)
        titleSelector = try c.decodeIfPresent(String.self, forKey: .titleSelector) ?? ""
        authorSelector = try c.decodeIfPresent(String.self, forKey: .authorSelector) ?? ""
        introSelector = try c.decodeIfPresent(String.self, forKey: .introSelector) ?? ""
        chapterLinkSelector = try c.decodeIfPresent(String.self, forKey: .chapterLinkSelector) ?? ""
        catalogNextPageSelector = try c.decodeIfPresent(String.self, forKey: .catalogNextPageSelector) ?? ""
        contentSelector = try c.decodeIfPresent(String.self, forKey: .contentSelector) ?? ""
        prevPageSelector = try c.decodeIfPresent(String.self, forKey: .prevPageSelector) ?? ""
        nextPageSelector = try c.decodeIfPresent(String.self, forKey: .nextPageSelector) ?? ""
        removeSelectors = try c.decodeIfPresent(String.self, forKey: .removeSelectors) ?? "script, style, ins, .ads, .ad, [id*='ad']"
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public mutating func setSelector(_ selector: String, for field: PickField) {
        switch field {
        case .bookTitle: titleSelector = selector
        case .author: authorSelector = selector
        case .intro: introSelector = selector
        case .chapterList: chapterLinkSelector = selector
        case .catalogNextPage: catalogNextPageSelector = selector
        case .contentBody: contentSelector = selector
        case .prevPage: prevPageSelector = selector
        case .nextPage: nextPageSelector = selector
        }
        updatedAt = Date()
    }

    public func selector(for field: PickField) -> String {
        switch field {
        case .bookTitle: return titleSelector
        case .author: return authorSelector
        case .intro: return introSelector
        case .chapterList: return chapterLinkSelector
        case .catalogNextPage: return catalogNextPageSelector
        case .contentBody: return contentSelector
        case .prevPage: return prevPageSelector
        case .nextPage: return nextPageSelector
        }
    }
}

// MARK: - 章节元数据（轻量化，避免列表滚动/预加载卡顿）
public struct NovelChapter: Codable, Identifiable, Equatable {
    public var id: String { url }
    public var index: Int
    public var title: String
    public var url: String
}

public struct NovelBook: Codable, Identifiable, Equatable {
    public var id: String
    public var sourceURL: String
    public var domain: String
    public var title: String = ""
    public var author: String = ""
    public var intro: String = ""
    public var chapters: [NovelChapter] = []
    public var updatedAt: Date = Date()

    public init(sourceURL: String, domain: String) {
        self.id = UUID().uuidString
        self.sourceURL = sourceURL
        self.domain = domain
    }

    public func renderTXT(contents: [String: String], transform: (String) -> String) -> String {
        var lines: [String] = []
        if !title.isEmpty { lines.append(title) }
        if !author.isEmpty { lines.append("作者：\(author)") }
        if !intro.isEmpty {
            lines.append("")
            lines.append("【简介】")
            lines.append(intro)
        }
        lines.append("")
        lines.append(String(repeating: "=", count: 24))
        for ch in chapters {
            lines.append("")
            lines.append(ch.title)
            lines.append("")
            let raw = contents[ch.url] ?? "（未抓取正文）"
            lines.append(transform(raw))
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 导出用完整结构
public struct NovelExportPayload: Codable {
    public struct ExportChapter: Codable {
        public let index: Int
        public let title: String
        public let url: String
        public let content: String?
    }
    public let title: String
    public let author: String
    public let intro: String
    public let sourceURL: String
    public let chapters: [ExportChapter]
}

// MARK: - 书签（对标 Legado 书签）
public struct BookBookmark: Codable, Identifiable, Equatable {
    public var id: String { chapterURL }
    public var chapterIndex: Int
    public var chapterTitle: String
    public var chapterURL: String
    public var createdAt: Date = Date()
}

// MARK: - 净化替换规则（对标 Legado replaceRule）
public struct ReplaceRule: Codable, Identifiable, Equatable {
    public var id: UUID = UUID()
    public var name: String
    public var pattern: String
    public var replacement: String
    public var isRegex: Bool
    public var isEnabled: Bool = true

    public init(name: String, pattern: String, replacement: String = "", isRegex: Bool = false, isEnabled: Bool = true) {
        self.id = UUID()
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.isRegex = isRegex
        self.isEnabled = isEnabled
    }

    public static let defaults: [ReplaceRule] = [
        ReplaceRule(name: "收藏提示语", pattern: #"(请|天才一秒)?记住本站地址[^\n]{0,40}"#, replacement: "", isRegex: true, isEnabled: true),
        ReplaceRule(name: "本章未完", pattern: #"[\(（]?本章未完[，,。、\s]*点击下一页[^\n\）\)]*[\)）]?"#, replacement: "", isRegex: true, isEnabled: true),
        ReplaceRule(name: "推广域名", pattern: #"(www\.)?[a-zA-Z0-9-]+\.(com|cn|net|org|cc|la|vip|top)\s*(最新章节|全文阅读)?"#, replacement: "", isRegex: true, isEnabled: false)
    ]
}

// MARK: - 文字与背景自定义颜色对
public struct ThemeColorPair: Codable, Equatable {
    public var textHex: String
    public var bgHex: String

    public init(textHex: String, bgHex: String) {
        self.textHex = textHex
        self.bgHex = bgHex
    }
}

// MARK: - 阅读模式背景主题（微信读书 / 预设1~5 / 自定义，均支持长按自定义）
public enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case weread = "微信读书"
    case preset1 = "预设1"
    case preset2 = "预设2"
    case preset3 = "预设3"
    case preset4 = "预设4"
    case preset5 = "预设5"
    case custom = "自定义"

    public var id: String { rawValue }

    public var defaultColors: ThemeColorPair {
        switch self {
        case .weread:  return ThemeColorPair(textHex: "#1F1F1F", bgHex: "#F3F1EC")
        case .preset1: return ThemeColorPair(textHex: "#2B2620", bgHex: "#F6EFE0")
        case .preset2: return ThemeColorPair(textHex: "#3B2F23", bgHex: "#EADDC1")
        case .preset3: return ThemeColorPair(textHex: "#1E2E22", bgHex: "#CCE8CF")
        case .preset4: return ThemeColorPair(textHex: "#1E1F22", bgHex: "#D6D8DB")
        case .preset5: return ThemeColorPair(textHex: "#D1D1D6", bgHex: "#1C1C1E")
        case .custom:  return ThemeColorPair(textHex: "#1C1C1E", bgHex: "#FFFFFF")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        if let exact = ReaderTheme(rawValue: raw) {
            self = exact
            return
        }
        switch raw {
        case "纸色": self = .preset1
        case "羊皮": self = .preset2
        case "护眼": self = .preset3
        case "浅灰": self = .preset4
        case "夜间": self = .preset5
        default: self = .weread
        }
    }
}

// MARK: - 翻页动画（覆盖 / 滑动 / 仿真 / 滚动 / 无动画）
public enum PageTurnAnimation: String, Codable, CaseIterable, Identifiable {
    case cover = "覆盖"
    case slide = "滑动"
    case simulation = "仿真"
    case scroll = "滚动"
    case none = "无动画"

    public var id: String { rawValue }
}


// MARK: - 翻页模式

// MARK: - 九宫格点击区域动作（对标 Legado 点击区域设置）
public enum ClickZoneAction: String, Codable, CaseIterable, Identifiable {
    case none = "无"
    case menu = "菜单"
    case prevPage = "上一页"
    case nextPage = "下一页"
    case prevChapter = "上一章"
    case nextChapter = "下一章"
    case catalog = "目录"
    case tts = "朗读"
    case bookmark = "书签"
    case search = "搜索"

    public var id: String { rawValue }
}

// 9 宫格索引: 0左上 1中上 2右上 / 3左中 4正中 5右中 / 6左下 7中下 8右下
public struct ClickZoneConfig: Codable, Equatable {
    public var actions: [ClickZoneAction] = [
        .prevPage, .prevPage, .nextPage,
        .prevPage, .menu,     .nextPage,
        .prevPage, .nextPage, .nextPage
    ]

    public init() {}

    public func action(at index: Int) -> ClickZoneAction {
        guard actions.indices.contains(index) else { return .menu }
        return actions[index]
    }

    public mutating func setAction(_ action: ClickZoneAction, at index: Int) {
        guard actions.indices.contains(index) else { return }
        actions[index] = action
    }

    public static let zoneNames: [String] = [
        "左上", "中上", "右上",
        "左中", "正中", "右中",
        "左下", "中下", "右下"
    ]
}

public enum ReaderPageMode: String, Codable, CaseIterable, Identifiable {
    case scroll = "滚动"
    case tapPage = "点击翻页"
    public var id: String { rawValue }
}

// MARK: - 书架条目（持久化保存到本地磁盘）
public struct BookshelfBook: Codable, Identifiable, Equatable {
    public var id: String { book.sourceURL.isEmpty ? book.id : book.sourceURL }
    public var book: NovelBook
    public var domain: String
    public var contentSelector: String
    public var cachedCount: Int
    public var lastChapterIndex: Int
    public var updatedAt: Date
}

public enum ChineseScriptMode: String, Codable, CaseIterable, Identifiable {
    case original = "原样"
    case simplified = "简"
    case traditional = "繁"

    public var id: String { rawValue }
}

// MARK: - 持久化阅读界面设置（对标 Legado readConfig）
public struct ReaderSettings: Codable, Equatable {
    public var fontSize: Double = 18
    public var letterSpacing: Double = 0
    public var lineSpacing: Double = 8
    public var paragraphSpacing: Double = 12
    public var horizontalPadding: Double = 22
    public var firstLineIndent: Bool = true
    public var theme: ReaderTheme = .weread
    public var themeOverrides: [String: ThemeColorPair] = [:]
    public var scriptMode: ChineseScriptMode = .original
    public var keepScreenAwake: Bool = false
    public var enableImageOCR: Bool = true
    public var speechRate: Float = 0.50
    public var pageMode: ReaderPageMode = .tapPage
    public var pageAnimation: PageTurnAnimation = .cover
    public var autoScrollSpeed: Double = 36
    public var boldText: Bool = false
    public var clickZones: ClickZoneConfig = ClickZoneConfig()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 18
        letterSpacing = try c.decodeIfPresent(Double.self, forKey: .letterSpacing) ?? 0
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? 8
        paragraphSpacing = try c.decodeIfPresent(Double.self, forKey: .paragraphSpacing) ?? 12
        horizontalPadding = try c.decodeIfPresent(Double.self, forKey: .horizontalPadding) ?? 22
        firstLineIndent = try c.decodeIfPresent(Bool.self, forKey: .firstLineIndent) ?? true
        theme = try c.decodeIfPresent(ReaderTheme.self, forKey: .theme) ?? .weread
        themeOverrides = try c.decodeIfPresent([String: ThemeColorPair].self, forKey: .themeOverrides) ?? [:]
        scriptMode = try c.decodeIfPresent(ChineseScriptMode.self, forKey: .scriptMode) ?? .original
        keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? false
        enableImageOCR = try c.decodeIfPresent(Bool.self, forKey: .enableImageOCR) ?? true
        speechRate = try c.decodeIfPresent(Float.self, forKey: .speechRate) ?? 0.50
        let decodedPageMode = try c.decodeIfPresent(ReaderPageMode.self, forKey: .pageMode) ?? .tapPage
        pageMode = decodedPageMode
        pageAnimation = try c.decodeIfPresent(PageTurnAnimation.self, forKey: .pageAnimation) ?? (decodedPageMode == .scroll ? .scroll : .cover)
        autoScrollSpeed = try c.decodeIfPresent(Double.self, forKey: .autoScrollSpeed) ?? 36
        boldText = try c.decodeIfPresent(Bool.self, forKey: .boldText) ?? false
        clickZones = try c.decodeIfPresent(ClickZoneConfig.self, forKey: .clickZones) ?? ClickZoneConfig()
    }

    public func colors(for t: ReaderTheme) -> ThemeColorPair {
        return themeOverrides[t.rawValue] ?? t.defaultColors
    }

    public mutating func setColors(_ pair: ThemeColorPair, for t: ReaderTheme) {
        themeOverrides[t.rawValue] = pair
    }

    public mutating func resetColors(for t: ReaderTheme) {
        themeOverrides.removeValue(forKey: t.rawValue)
    }

    public func formatText(_ raw: String, rules: [ReplaceRule]) -> String {
        var text = raw
        // 1. 应用净化替换规则
        for rule in rules where rule.isEnabled && !rule.pattern.isEmpty {
            if rule.isRegex {
                if let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive]) {
                    let range = NSRange(text.startIndex..., in: text)
                    text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: rule.replacement)
                }
            } else {
                text = text.replacingOccurrences(of: rule.pattern, with: rule.replacement)
            }
        }
        // 2. 简繁转换（系统原生 StringTransform）
        switch scriptMode {
        case .simplified:
            if let converted = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) {
                text = converted
            }
        case .traditional:
            if let converted = text.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) {
                text = converted
            }
        case .original:
            break
        }
        // 3. 清理多余空行
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }

    public func paragraphs(from raw: String, rules: [ReplaceRule]) -> [String] {
        let cleaned = formatText(raw, rules: rules)
        return cleaned
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { firstLineIndent ? "　　\($0)" : $0 }
    }
}

// MARK: - 持久化存储（规则 / 排版设置 / 净化规则 / 书签 / 阅读进度）
public final class NovelStorage {
    public static let shared = NovelStorage()
    private let rulesKey = "gnoix.novelparser.rules.v1"
    private let readerSettingsKey = "gnoix.novelparser.readersettings.v1"
    private let replaceRulesKey = "gnoix.novelparser.replacerules.v1"
    private let progressKey = "gnoix.novelparser.progress.v1"
    private let bookmarksKey = "gnoix.novelparser.bookmarks.v1"

    private init() {}

    public func loadRules() -> [String: NovelSiteRule] {
        guard let data = UserDefaults.standard.data(forKey: rulesKey),
              let dict = try? JSONDecoder().decode([String: NovelSiteRule].self, from: data) else { return [:] }
        return dict
    }

    public func saveRule(_ rule: NovelSiteRule) {
        guard !rule.domain.isEmpty else { return }
        var all = loadRules()
        all[rule.domain] = rule
        if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: rulesKey) }
    }

    public func deleteRule(domain: String) {
        var all = loadRules()
        all.removeValue(forKey: domain)
        if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: rulesKey) }
    }

    public func rule(for url: URL?) -> NovelSiteRule? {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        return loadRules()[host]
    }

    public func loadReaderSettings() -> ReaderSettings {
        guard let data = UserDefaults.standard.data(forKey: readerSettingsKey),
              let s = try? JSONDecoder().decode(ReaderSettings.self, from: data) else { return ReaderSettings() }
        return s
    }

    public func saveReaderSettings(_ settings: ReaderSettings) {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: readerSettingsKey) }
    }

    public func loadReplaceRules() -> [ReplaceRule] {
        guard let data = UserDefaults.standard.data(forKey: replaceRulesKey),
              let list = try? JSONDecoder().decode([ReplaceRule].self, from: data) else { return ReplaceRule.defaults }
        return list
    }

    public func saveReplaceRules(_ rules: [ReplaceRule]) {
        if let data = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(data, forKey: replaceRulesKey) }
    }

    public func saveProgress(bookKey: String, chapterIndex: Int) {
        guard !bookKey.isEmpty else { return }
        var dict = UserDefaults.standard.dictionary(forKey: progressKey) as? [String: Int] ?? [:]
        dict[bookKey] = chapterIndex
        UserDefaults.standard.set(dict, forKey: progressKey)
    }

    public func loadProgress(bookKey: String) -> Int? {
        guard !bookKey.isEmpty else { return nil }
        let dict = UserDefaults.standard.dictionary(forKey: progressKey) as? [String: Int] ?? [:]
        return dict[bookKey]
    }

    public func loadBookmarks(bookKey: String) -> [BookBookmark] {
        guard let data = UserDefaults.standard.data(forKey: bookmarksKey),
              let dict = try? JSONDecoder().decode([String: [BookBookmark]].self, from: data) else { return [] }
        return dict[bookKey] ?? []
    }

    public func saveBookmarks(_ list: [BookBookmark], bookKey: String) {
        guard !bookKey.isEmpty else { return }
        var dict: [String: [BookBookmark]] = [:]
        if let data = UserDefaults.standard.data(forKey: bookmarksKey),
           let existing = try? JSONDecoder().decode([String: [BookBookmark]].self, from: data) {
            dict = existing
        }
        dict[bookKey] = list
        if let data = try? JSONEncoder().encode(dict) { UserDefaults.standard.set(data, forKey: bookmarksKey) }
    }

    // MARK: - 书架与章节正文磁盘持久化
    private var bookshelfDir: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("GnoixNovelParser", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func safeFileName(for key: String) -> String {
        let hash = key.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return String(format: "%016llx", hash)
    }

    public func loadBookshelf() -> [BookshelfBook] {
        let url = bookshelfDir.appendingPathComponent("bookshelf.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([BookshelfBook].self, from: data) else { return [] }
        return list.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func saveBookshelf(_ list: [BookshelfBook]) {
        let url = bookshelfDir.appendingPathComponent("bookshelf.json")
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func saveChapterCache(bookKey: String, contents: [String: String]) {
        guard !bookKey.isEmpty else { return }
        let url = bookshelfDir.appendingPathComponent("cache_\(safeFileName(for: bookKey)).json")
        if let data = try? JSONEncoder().encode(contents) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func loadChapterCache(bookKey: String) -> [String: String] {
        guard !bookKey.isEmpty else { return [:] }
        let url = bookshelfDir.appendingPathComponent("cache_\(safeFileName(for: bookKey)).json")
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    public func deleteChapterCache(bookKey: String) {
        guard !bookKey.isEmpty else { return }
        let url = bookshelfDir.appendingPathComponent("cache_\(safeFileName(for: bookKey)).json")
        try? FileManager.default.removeItem(at: url)
    }
}