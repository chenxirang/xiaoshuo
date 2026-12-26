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
        case .result: return "4.结果导出"
        }
    }

    public var tip: String {
        switch self {
        case .detail: return "先浏览到小说详情页，开启「定位」点击书名/作者/简介元素，再点抓取。"
        case .catalog: return "手动打开小说目录页，开启「定位」点击任意一章标题，系统会自动匹配整页目录。"
        case .content: return "手动打开任意一章正文页，开启「定位」点击正文区域，即可预览或批量抓取全部章节。"
        case .result: return "已抓取的小说简介、目录与正文，可预览阅读或导出为 TXT / JSON。"
        }
    }
}

// MARK: - 当前定位目标字段
public enum PickField: String, CaseIterable, Identifiable {
    case bookTitle = "书名"
    case author = "作者"
    case intro = "简介"
    case chapterList = "章节链接"
    case catalogNextPage = "目录下一页(可选)"
    case contentBody = "正文内容"
    case nextPage = "下一页(可选)"

    public var id: String { rawValue }

    public static func fields(for step: ParseStep) -> [PickField] {
        switch step {
        case .detail: return [.bookTitle, .author, .intro]
        case .catalog: return [.chapterList, .catalogNextPage]
        case .content: return [.contentBody, .nextPage]
        case .result: return []
        }
    }
}

// MARK: - 站点解析规则（按域名保存）
public struct NovelSiteRule: Codable, Identifiable, Equatable {
    public var id: String { domain }
    public var domain: String
    public var titleSelector: String = ""
    public var authorSelector: String = ""
    public var introSelector: String = ""
    public var chapterLinkSelector: String = ""
    public var catalogNextPageSelector: String = ""
    public var contentSelector: String = ""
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
        case .nextPage: return nextPageSelector
        }
    }
}

// MARK: - 章节与书籍数据
public struct NovelChapter: Codable, Identifiable, Equatable {
    public var id: String { url }
    public var index: Int
    public var title: String
    public var url: String
    public var content: String?
    public var error: String?

    public var isFetched: Bool {
        if let content, !content.isEmpty { return true }
        return false
    }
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

    public var fetchedCount: Int {
        chapters.filter(\.isFetched).count
    }

    public func renderTXT() -> String {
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
            lines.append(ch.content ?? "（未抓取正文）")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 持久化存储（规则与书籍）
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
        var all = loadRules()
        all[rule.domain] = rule
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: rulesKey)
        }
    }

    public func rule(for url: URL?) -> NovelSiteRule? {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        return loadRules()[host]
    }
}
