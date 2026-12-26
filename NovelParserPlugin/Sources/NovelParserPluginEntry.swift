import Foundation
import SwiftUI
import GnoixPluginKit

/// Gnoix 动态插件入口类（与 manifest.json 中的 entryClass 保持一致）
@objc(GnoixNovelParserPlugin)
public final class GnoixNovelParserPlugin: NSObject, GnoixModuleRegistrar {
    public static let registrationOrder: Int = 500

    public override init() {
        super.init()
    }

    public static func register(routing: GnoixHostRouting) {
        let moduleID = "novelparser"
        guard !ModuleRegistry.shared.contains(id: moduleID) else { return }

        let descriptor = GnoixModuleDescriptor(
            id: moduleID,
            title: "小说解析",
            iconSystemName: "doc.text.magnifyingglass",
            order: registrationOrder,
            version: "1.0.0"
        )
        let registered = RegisteredModule(
            descriptor: descriptor,
            capabilities: []
        ) {
            NovelParserModule()
        }
        ModuleRegistry.shared.register(registered)
    }
}

private final class NovelParserModule: GnoixModule {
    static let descriptor = GnoixModuleDescriptor(
        id: "novelparser",
        title: "小说解析",
        iconSystemName: "doc.text.magnifyingglass",
        order: 500,
        version: "1.0.0"
    )

    static let capabilities: Set<GnoixCapability> = []

    func makeRootView(context: GnoixModuleContext) -> AnyView {
        AnyView(NovelParserRootView())
    }

    func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        nil
    }

    func moduleDidActivate() {}
    func moduleDidDeactivate() {}
    func moduleWillUnload() {}
}
