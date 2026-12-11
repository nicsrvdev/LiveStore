// InstalledAppOpener.swift — LiveStore P8-061
//
// 已装应用打开入口：客人版走 RuntimeService.launchGuest
// （与首页点客人同一条路，含虚拟模式带前台、经典模式、
// 证书门与 JIT 按需启用），侧载版走系统
// `LSApplicationWorkspace` 动态桥接。
//
// 侧载桥接说明：`openApplicationWithBundleID:` 是私有 API，
// 不硬链私有 framework、不加 bridging header、不新建 ObjC
// 文件——纯 Swift 经 `NSClassFromString` 动态查找；它返回
// BOOL，`perform` 带不回 BOOL，故用 `NSObject.method(for:)`
// 取 IMP 再 `unsafeBitCast` 成 C 函数指针调（`FLEXManager`
// 动态调用先例见 `UI/Views/CategoryDetailView.swift`）。
// 侧载打开必须用已装记录的 bundleIdentifier（重签后的
// 真实 ID），不能用源里的原始 ID，否则打不开。

import Foundation

/// 已装应用打开器（客人 / 侧载分流由调用方按已装记录
/// 的 target 决定；`bundleIdentifier` 一律传已装记录的
/// 真实 ID）。
public protocol InstalledAppOpener: Sendable {
    func openApp(bundleIdentifier: String, target: InstallationTarget) async throws
}

/// 系统应用打开桥接：给定 bundle ID，返回是否成功打开。
/// 默认实现走 `LSApplicationWorkspace`；可注入，单测不调
/// 真实 workspace。
public typealias ApplicationWorkspaceOpener = @Sendable (String) -> Bool

/// 默认打开器：客人走 `RuntimeService.launchGuest`，侧载走
/// `LSApplicationWorkspace` 动态桥接。
public final class DefaultInstalledAppOpener: InstalledAppOpener, Sendable {

    private let runtimeService: any RuntimeService
    private let workspaceOpener: ApplicationWorkspaceOpener

    public init(
        runtimeService: any RuntimeService,
        workspaceOpener: ApplicationWorkspaceOpener? = nil
    ) {
        self.runtimeService = runtimeService
        self.workspaceOpener = workspaceOpener ?? Self.defaultWorkspaceOpener
    }

    public func openApp(bundleIdentifier: String, target: InstallationTarget) async throws {
        switch target {
        case .guest:
            try await runtimeService.launchGuest(bundleID: bundleIdentifier)
        case .sideloaded:
            guard workspaceOpener(bundleIdentifier) else {
                throw AppError.runtime(
                    reason: LocalizedText.string(
                        "sources.detail.open.failed", bundleIdentifier
                    )
                )
            }
        }
    }

    /// 默认 workspace 调用：动态查找 `LSApplicationWorkspace`
    /// → `defaultWorkspace` → `openApplicationWithBundleID:`，
    /// 任一步查不到 / 返回 false 都算打开失败（false，不抛错，
    /// 由调用方按 `sources.detail.open.failed` 诚实报错）。
    private static func defaultWorkspaceOpener(bundleIdentifier: String) -> Bool {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              let workspace = workspaceClass.perform(
                NSSelectorFromString("defaultWorkspace")
              )?.takeUnretainedValue() as? NSObject
        else { return false }
        let selector = NSSelectorFromString("openApplicationWithBundleID:")
        guard workspace.responds(to: selector),
              let method = workspace.method(for: selector)
        else { return false }
        typealias OpenApplicationIMP = @convention(c) (AnyObject, Selector, NSString) -> Bool
        let implementation = unsafeBitCast(method, to: OpenApplicationIMP.self)
        return implementation(workspace, selector, bundleIdentifier as NSString)
    }
}
