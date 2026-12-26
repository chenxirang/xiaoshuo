import Foundation

// MARK: - 抓取步骤
public enum ParseStep: Int, CaseIterable, Identifiable {
    case detail = 0
    case catalog = 1
    case content = 2
    case result = 3

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .detail: return "1.详情页"
        case .catalog: return "2.目录页"
        case .content: return "3.正文页"
        case .result: return "4.阅读导出"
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
        case .result: return []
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
        case .author: authorSelector
        case .intro: introSelector
        case .chapterList: return chapterLinkSelector
        case .catalogNextPage: return catalogNextPageSelector
        case .contentBody: return contentSelector
        case .prevPage: return prevPageSelector
        case .nextPage: return nextPageSelector
        }
    }
}

// MARK: - 章节元数据（轻量化，避免列表滚动/预加载刷新卡顿）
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

    public func renderTXT(contents: [String: String]) -> String {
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
            lines.append(contents[ch.url] ?? "（未抓取正文）")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 导出用完整结构（包含正文）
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

// MARK: - 阅读模式背景主题
public enum ReaderTheme: String, CaseIterable, Identifiable {
    case paper = "纸色"
    case green = "护眼"
    case gray = "浅灰"
    case night = "夜间"

    public var id: String { rawValue }
}

// MARK: - 持久化存储（按域名保存规则）
public final class NovelStorage {
    public static let shared = NovelStorage()
    private let rulesKey = "gnoix.novelparser.rules.v1"

    private init() {}

    public func loadRules() -> [String: NovelSiteRule] {
        guard let data = UserDefaults.standard.data(forKey: rulesKey),
              let dict = try? JSONDecoder().decode([String: NovelSiteRule].self, from: data) else {
            return [:]
        }
        return dict
    }

    public func saveRule(_ rule: NovelSiteRule) {
        guard !rule.domain.isEmpty else { return }
        var all = loadRules()
        all[rule.domain] = rule
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: rulesKey)
        }
    }

    public func deleteRule(domain: String) {
        var all = loadRules()
        all.removeValue(forKey: domain)
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: rulesKey)
        }
    }

    public func rule(for url: URL?) -> NovelSiteRule? {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        return loadRules()[host]
    }
}
