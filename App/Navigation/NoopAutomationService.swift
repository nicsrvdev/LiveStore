import Foundation

/// 占位自动化服务：Phase 1 骨架实现，遵循 `Automation/AutomationService.swift` 的协议。
///
/// - `handleDeepLink`：Phase 1 无任何已注册处理器，一律返回 `false`（不静默成功）。
/// - `performShortcutAction`：抛出 `AppError.unknown`（Not implemented — Phase 5），
///   AppIntents 实体留到 Phase 5。
/// - `registerSchemeHandler`：Phase 1 不保留处理器（无持久化需求），调用仅记录；
///   真实实现（Phase 2+）须保留处理器并按注册顺序分发。
/// 替换点：`DependencyContainer.makeDefault()`。
public final class NoopAutomationService: AutomationService, Sendable {

    public init() {}

    public func handleDeepLink(_ url: URL) async -> Bool {
        false
    }

    public func performShortcutAction(_ action: ShortcutAction, bundleID: String?) async throws {
        throw AppError.unknown(reason: "Not implemented — Phase 5")
    }

    public func registerSchemeHandler(_ handler: any URLSchemeHandler) {
        // Phase 1 占位：不保留处理器；handleDeepLink 一律返回 false。
        // 真实实现须保留并分发，见 AutomationService 协议文档。
    }
}
